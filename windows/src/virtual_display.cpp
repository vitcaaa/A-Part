#include "virtual_display.h"
#include "capture.h"
#include "i18n.h"
#include "resources.h"
#include <initguid.h>
#include <cfgmgr32.h>
#include <devguid.h>
#include <setupapi.h>
#include <swdevice.h>

#pragma comment(lib, "setupapi.lib")
#pragma comment(lib, "cfgmgr32.lib")
#pragma comment(lib, "swdevice.lib")

namespace vdd
{
    static constexpr wchar_t kHardwareId[] = L"APartDisplay";
    static constexpr wchar_t kMonitorId[] = L"#APT0001#";
    static constexpr wchar_t kKey[] = L"SOFTWARE\\APart\\Display";
    static const std::pair<const wchar_t*, int> kFiles[] = {
        { L"APartDisplay.inf", RES_DISPLAY_INF }, { L"APartDisplay.cat", RES_DISPLAY_CAT }, { L"APartDisplay.dll", RES_DISPLAY_DLL } };

    static std::wstring Dir() { return paths::InstallDir() + L"\\display"; }

    static std::wstring Prop(HDEVINFO set, SP_DEVINFO_DATA& d, DWORD prop)
    {
        wchar_t buf[2048] = {};
        return SetupDiGetDeviceRegistryPropertyW(set, &d, prop, nullptr, (PBYTE)buf, sizeof(buf) - 4, nullptr) ? buf : L"";
    }

    static void ForEachDevice(const wchar_t* hardwareId, const std::function<void(HDEVINFO, SP_DEVINFO_DATA&)>& visit)
    {
        HDEVINFO set = SetupDiGetClassDevsW(&GUID_DEVCLASS_DISPLAY, nullptr, nullptr, 0);
        if (set == INVALID_HANDLE_VALUE) return;
        SP_DEVINFO_DATA d = { sizeof(d) };
        for (DWORD i = 0; SetupDiEnumDeviceInfo(set, i, &d); i++) if (IEquals(Prop(set, d, SPDRP_HARDWAREID), hardwareId)) visit(set, d);
        SetupDiDestroyDeviceInfoList(set);
    }

    static void RemoveDevices(const wchar_t* hardwareId)
    {
        ForEachDevice(hardwareId, [&](HDEVINFO set, SP_DEVINFO_DATA& d) {
            bool ok = SetupDiCallClassInstaller(DIF_REMOVE, set, &d);
            Log(L"virtual display: device %s %s", hardwareId, ok ? L"removed" : WinError(GetLastError()).c_str());
        });
    }

    static void DeletePackage(const std::wstring& inf)
    {
        if (!Lower(inf).starts_with(L"oem")) return;
        auto r = RunProcess(L"\"" + paths::System32(L"pnputil.exe") + L"\" /delete-driver " + inf + L" /uninstall /force");
        Log(L"virtual display: %s deleted (%d)", inf.c_str(), r.code);
    }

    static void RemoveOldDriver()
    {
        const wchar_t* key = L"SOFTWARE\\MikeTheTech\\VirtualDisplayDriver";
        const std::wstring dir = paths::InstallDir() + L"\\vdd";
        if (!IEquals(RegString(HKEY_LOCAL_MACHINE, key, L"VDDPATH"), dir)) return;
        std::wstring inf;
        ForEachDevice(L"Root\\MttVDD", [&](HDEVINFO set, SP_DEVINFO_DATA& d) {
            inf = RegString(HKEY_LOCAL_MACHINE, L"SYSTEM\\CurrentControlSet\\Control\\Class\\" + Prop(set, d, SPDRP_DRIVER), L"InfPath");
        });
        RemoveDevices(L"Root\\MttVDD");
        DeletePackage(inf);
        RegDeleteTreeW(HKEY_LOCAL_MACHINE, key);
        for (auto* f : { L"MttVDD.inf", L"MttVDD.cat", L"MttVDD.dll", L"LICENSE.txt", L"vdd_settings.xml", L"installed.txt" })
            DeleteFileW((dir + L"\\" + f).c_str());
        RemoveDirectoryW(dir.c_str());
    }

    std::wstring Install()
    {
        try { RemoveOldDriver(); }
        catch (const std::exception& e) { Log(L"virtual display: old driver: %s", Wide(e.what()).c_str()); }
        if (Resource(RES_DISPLAY_INF).empty() || Resource(RES_DISPLAY_CAT).empty()) return T(S::VddNotBundled);
        try
        {
            CreateDirectoryW(Dir().c_str(), nullptr);
            for (auto& [name, res] : kFiles)
            {
                auto data = Resource(res);
                std::wstring path = Dir() + L"\\" + name;
                if (!WriteFileBytes(path, data.data(), data.size())) throw Error(path + L": " + WinError(GetLastError()));
            }
            DeletePackage(RegString(HKEY_LOCAL_MACHINE, kKey, L"Inf"));
            wchar_t stored[MAX_PATH] = {};
            PWSTR name = nullptr;
            if (!SetupCopyOEMInfW((Dir() + L"\\APartDisplay.inf").c_str(), nullptr, SPOST_PATH, 0, stored, ARRAYSIZE(stored), nullptr, &name))
            {
                DWORD err = GetLastError();
                Log(L"virtual display: driver was not added: %s", WinError(err).c_str());
                return T(S::VddDriverFailed, { WinError(err) });
            }
            RegSet(HKEY_LOCAL_MACHINE, kKey, L"Inf", std::wstring(name));
            Log(L"virtual display: driver added as %s", name);
            return {};
        }
        catch (const Error& e)
        {
            Log(L"virtual display: %s", e.text.c_str());
            return e.text;
        }
    }

    void Uninstall()
    {
        RemoveOldDriver();
        RemoveDevices(kHardwareId);
        DeletePackage(RegString(HKEY_LOCAL_MACHINE, kKey, L"Inf"));
    }

    struct Displays
    {
        bool known = false;
        bool enough = false;
        bool ours = false, oursActive = false;
        std::wstring oursName;
        int width = 0, height = 0;
        std::wstring text;
    };

    static Displays Look()
    {
        Displays r;
        std::vector<DISPLAYCONFIG_PATH_INFO> paths;
        std::vector<DISPLAYCONFIG_MODE_INFO> modes;
        LONG rc = ERROR_INSUFFICIENT_BUFFER;
        for (int i = 0; i < 3 && rc == ERROR_INSUFFICIENT_BUFFER; i++)
        {
            UINT32 np = 0, nm = 0;
            if (GetDisplayConfigBufferSizes(QDC_ALL_PATHS, &np, &nm) != ERROR_SUCCESS) return r;
            paths.resize(np);
            modes.resize(nm);
            rc = QueryDisplayConfig(QDC_ALL_PATHS, &np, paths.data(), &nm, modes.data(), nullptr);
            if (rc == ERROR_SUCCESS) { paths.resize(np); modes.resize(nm); }
        }
        if (rc != ERROR_SUCCESS) return r;
        r.known = true;

        struct Target { LUID gpu; UINT32 id; bool active; int width; };
        std::vector<Target> targets;
        for (auto& p : paths)
        {
            const auto& t = p.targetInfo;
            const bool active = p.flags & DISPLAYCONFIG_PATH_ACTIVE;
            if (!t.targetAvailable && !active) continue;
            int w = 0, h = 0;
            bool primary = false;
            if (active && p.sourceInfo.modeInfoIdx < modes.size())
            {
                const auto& s = modes[p.sourceInfo.modeInfoIdx].sourceMode;
                w = (int)s.width;
                h = (int)s.height;
                primary = s.position.x == 0 && s.position.y == 0;
            }
            auto known = std::find_if(targets.begin(), targets.end(), [&](const Target& k) {
                return k.id == t.id && k.gpu.LowPart == t.adapterId.LowPart && k.gpu.HighPart == t.adapterId.HighPart; });
            const bool seen = known != targets.end();
            if (seen && (!active || known->active)) continue;
            if (seen) *known = { t.adapterId, t.id, true, w };
            else targets.push_back({ t.adapterId, t.id, active, w });

            DISPLAYCONFIG_TARGET_DEVICE_NAME n = {};
            n.header = { DISPLAYCONFIG_DEVICE_INFO_GET_TARGET_NAME, sizeof(n), t.adapterId, t.id };
            DisplayConfigGetDeviceInfo(&n.header);
            if (std::wstring(n.monitorDevicePath).find(kMonitorId) != std::wstring::npos)
            {
                r.ours = true;
                r.oursActive |= active;
                DISPLAYCONFIG_SOURCE_DEVICE_NAME s = {};
                s.header = { DISPLAYCONFIG_DEVICE_INFO_GET_SOURCE_NAME, sizeof(s), p.sourceInfo.adapterId, p.sourceInfo.id };
                if (active && DisplayConfigGetDeviceInfo(&s.header) == ERROR_SUCCESS) r.oursName = s.viewGdiDeviceName;
                continue;
            }
            const auto tech = t.outputTechnology;
            const bool analog = tech == DISPLAYCONFIG_OUTPUT_TECHNOLOGY_HD15 && t.targetAvailable && !active;
            const bool real = (t.targetAvailable && n.flags.edidIdsValid) || analog || (active && w >= 1280);
            r.enough |= real;
            if (primary && real) { r.width = w; r.height = h; }
            wchar_t line[200];
            swprintf_s(line, L"%s[%s, output %d, %s%s%s, %dx%d]", r.text.empty() ? L"" : L" ", n.monitorFriendlyDeviceName[0] ? n.monitorFriendlyDeviceName : L"no name",
                       (int)tech, t.targetAvailable ? L"connected" : L"not connected", n.flags.edidIdsValid ? L"" : L", no EDID", active ? L", on" : L"", w, h);
            r.text += line;
        }
        return r;
    }

    class Device
    {
        HSWDEVICE h_ = nullptr;

        struct Wait { HANDLE done; HRESULT hr; std::wstring id; };
        static void WINAPI Created(HSWDEVICE, HRESULT hr, void* ctx, PCWSTR id)
        {
            auto* w = (Wait*)ctx;
            w->hr = hr;
            if (id) w->id = id;
            SetEvent(w->done);
        }

    public:
        std::wstring id;
        ~Device() { Close(); }
        explicit operator bool() const { return h_ != nullptr; }

        bool Open()
        {
            SW_DEVICE_CREATE_INFO info = { sizeof(info) };
            info.pszInstanceId = L"Display";
            info.pszzHardwareIds = L"APartDisplay\0";
            info.CapabilityFlags = SWDeviceCapabilitiesRemovable | SWDeviceCapabilitiesSilentInstall | SWDeviceCapabilitiesDriverRequired;
            info.pszDeviceDescription = L"A/Part Display";
            Handle done(CreateEventW(nullptr, TRUE, FALSE, nullptr));
            Wait wait = { done.get(), E_FAIL, {} };
            HRESULT hr = SwDeviceCreate(L"APart", L"HTREE\\ROOT\\0", &info, 0, nullptr, Created, &wait, &h_);
            if (SUCCEEDED(hr))
            {
                WaitForSingleObject(done.get(), 30'000);
                hr = wait.hr;
            }
            if (SUCCEEDED(hr)) { id = wait.id; return true; }
            Log(L"virtual display: device was not created: %08X", hr);
            Close();
            return false;
        }

        void Close()
        {
            if (h_) SwDeviceClose(h_);
            h_ = nullptr;
        }

        ULONG Problem() const
        {
            DEVINST dev;
            ULONG status = 0, problem = 0;
            if (CM_Locate_DevNodeW(&dev, (DEVINSTID_W)id.c_str(), CM_LOCATE_DEVNODE_NORMAL) != CR_SUCCESS) return (ULONG)-1;
            return CM_Get_DevNode_Status(&status, &problem, dev, 0) == CR_SUCCESS ? problem : (ULONG)-1;
        }
    };

    static void Remember(int width, int height)
    {
        if (width < 1280 || height < 720) return;
        if (RegDword(HKEY_LOCAL_MACHINE, kKey, L"Width", 0) != (DWORD)width) RegSet(HKEY_LOCAL_MACHINE, kKey, L"Width", (DWORD)width);
        if (RegDword(HKEY_LOCAL_MACHINE, kKey, L"Height", 0) != (DWORD)height) RegSet(HKEY_LOCAL_MACHINE, kKey, L"Height", (DWORD)height);
    }

    static void SetResolution(const std::wstring& display)
    {
        DEVMODEW m = {};
        m.dmSize = sizeof(m);
        m.dmFields = DM_PELSWIDTH | DM_PELSHEIGHT;
        m.dmPelsWidth = RegDword(HKEY_LOCAL_MACHINE, kKey, L"Width", 1920) & ~1u;
        m.dmPelsHeight = RegDword(HKEY_LOCAL_MACHINE, kKey, L"Height", 1080) & ~1u;
        LONG rc = ChangeDisplaySettingsExW(display.c_str(), &m, nullptr, CDS_UPDATEREGISTRY, nullptr);
        Log(L"virtual display: on, %ux%u (%d)", m.dmPelsWidth, m.dmPelsHeight, rc);
    }

    void Watch()
    {
        constexpr DWORD kAbsentMs = 3000;
        Device device;
        ULONGLONG absentSince = 0, nextTry = 0, openedAt = 0;
        bool ready = false, nudged = false, complained = false;
        std::wstring lastText = L"?";
        for (;; Sleep(1000))
        {
            if (RegString(HKEY_LOCAL_MACHINE, kKey, L"Inf").empty()) { Sleep(10'000); continue; }
            desktop::Ensure();
            const Displays d = Look();
            if (!d.known) continue;
            const ULONGLONG now = GetTickCount64();
            if (d.text != lastText)
            {
                lastText = d.text;
                Log(L"displays: %s", d.text.empty() ? L"none" : d.text.c_str());
            }
            if (d.enough)
            {
                absentSince = 0;
                if (!d.oursActive) Remember(d.width, d.height);
                if (device)
                {
                    device.Close();
                    Log(L"virtual display: off, a monitor is connected");
                }
                continue;
            }
            if (!absentSince) absentSince = now;
            if (!device)
            {
                if (now - absentSince < kAbsentMs || now < nextTry) continue;
                Log(L"virtual display: no monitors, turning on");
                ready = nudged = complained = false;
                openedAt = now;
                if (!device.Open()) nextTry = now + 30'000;
                continue;
            }
            if (ready) continue;
            if (d.oursActive)
            {
                ready = true;
                SetResolution(d.oursName);
            }
            else if (d.ours && !nudged && now - openedAt > 3000)
            {
                nudged = true;
                LONG rc = SetDisplayConfig(0, nullptr, 0, nullptr, SDC_APPLY | SDC_USE_DATABASE_CURRENT);
                Log(L"virtual display: activation %d", rc);
            }
            else if (!complained && now - openedAt > 20'000)
            {
                complained = true;
                Log(L"virtual display: no picture from the driver, device problem %d", (int)device.Problem());
            }
        }
    }
}
