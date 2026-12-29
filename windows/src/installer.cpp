#include "installer.h"
#include "certs.h"
#include "config.h"
#include "menus.h"
#include "service.h"
#include "tray.h"
#include "ui.h"
#include "virtual_display.h"
#include <shellapi.h>
#include <shlobj.h>

namespace
{
    constexpr wchar_t kFirewallRule[] = L"APart remote access";

    struct ServiceHandle
    {
        SC_HANDLE h;
        explicit ServiceHandle(SC_HANDLE s) : h(s) {}
        ServiceHandle(const ServiceHandle&) = delete;
        ~ServiceHandle() { if (h) CloseServiceHandle(h); }
        operator SC_HANDLE() const { return h; }
    };

    bool ServiceExists(bool stopped = false)
    {
        ServiceHandle scm(OpenSCManagerW(nullptr, nullptr, SC_MANAGER_CONNECT));
        ServiceHandle s(scm ? OpenServiceW(scm, kServiceName, SERVICE_QUERY_STATUS) : nullptr);
        SERVICE_STATUS st = {};
        return s && (!stopped || (QueryServiceStatus(s, &st) && st.dwCurrentState == SERVICE_STOPPED));
    }

    bool WaitState(SC_HANDLE s, DWORD state, DWORD timeoutMs)
    {
        SERVICE_STATUS st;
        for (ULONGLONG end = GetTickCount64() + timeoutMs; QueryServiceStatus(s, &st) && GetTickCount64() < end; Sleep(200))
            if (st.dwCurrentState == state) return true;
        return false;
    }

    void StopService()
    {
        ServiceHandle scm(OpenSCManagerW(nullptr, nullptr, SC_MANAGER_CONNECT));
        ServiceHandle s(scm ? OpenServiceW(scm, kServiceName, SERVICE_STOP | SERVICE_QUERY_STATUS) : nullptr);
        SERVICE_STATUS st;
        if (!s) return;
        ControlService(s, SERVICE_CONTROL_STOP, &st);
        if (!WaitState(s, SERVICE_STOPPED, 40'000)) Log(L"the service did not stop in time");
    }

    void DescribeService(SC_HANDLE service, int port)
    {
        std::wstring text = T(S::ServiceDescription, { std::to_wstring(port) });
        SERVICE_DESCRIPTIONW d = { text.data() };
        ChangeServiceConfig2W(service, SERVICE_CONFIG_DESCRIPTION, &d);
    }

    void RegisterService(int port)
    {
        ServiceHandle scm(OpenSCManagerW(nullptr, nullptr, SC_MANAGER_CONNECT | SC_MANAGER_CREATE_SERVICE));
        if (!scm) throw Error(L"OpenSCManager: " + WinError(GetLastError()));
        std::wstring bin = L"\"" + paths::InstalledExe() + L"\" --service";
        SC_HANDLE raw = OpenServiceW(scm, kServiceName, SERVICE_ALL_ACCESS);
        if (raw)
        {
            if (!ChangeServiceConfigW(raw, SERVICE_WIN32_OWN_PROCESS, SERVICE_AUTO_START, SERVICE_ERROR_NORMAL, bin.c_str(), nullptr, nullptr, nullptr, nullptr, nullptr, L"A/Part"))
            {
                DWORD err = GetLastError();
                CloseServiceHandle(raw);
                throw Error(L"ChangeServiceConfig: " + WinError(err));
            }
        }
        else raw = CreateServiceW(scm, kServiceName, L"A/Part", SERVICE_ALL_ACCESS, SERVICE_WIN32_OWN_PROCESS, SERVICE_AUTO_START, SERVICE_ERROR_NORMAL,
                                  bin.c_str(), nullptr, nullptr, nullptr, nullptr, nullptr);
        ServiceHandle s(raw);
        if (!s) throw Error(L"CreateService: " + WinError(GetLastError()));

        DescribeService(s, port);
        SC_ACTION actions[] = { { SC_ACTION_RESTART, 2000 }, { SC_ACTION_RESTART, 5000 }, { SC_ACTION_RESTART, 10'000 } };
        SERVICE_FAILURE_ACTIONSW f = { 86'400, nullptr, nullptr, 3, actions };
        ChangeServiceConfig2W(s, SERVICE_CONFIG_FAILURE_ACTIONS, &f);
    }

    void StartServiceNow()
    {
        ServiceHandle scm(OpenSCManagerW(nullptr, nullptr, SC_MANAGER_CONNECT));
        ServiceHandle s(scm ? OpenServiceW(scm, kServiceName, SERVICE_START | SERVICE_QUERY_STATUS) : nullptr);
        if (!s || (!StartServiceW(s, 0, nullptr) && GetLastError() != ERROR_SERVICE_ALREADY_RUNNING)) throw Error(L"StartService: " + WinError(GetLastError()));
        if (!WaitState(s, SERVICE_RUNNING, 15'000)) throw Error(L"StartService: " + WinError(ERROR_SERVICE_REQUEST_TIMEOUT));
    }

    void DeleteServiceNow()
    {
        ServiceHandle scm(OpenSCManagerW(nullptr, nullptr, SC_MANAGER_CONNECT));
        ServiceHandle s(scm ? OpenServiceW(scm, kServiceName, DELETE) : nullptr);
        if (s) DeleteService(s);
    }

    void Netsh(const std::wstring& args)
    {
        auto r = RunProcess(L"\"" + paths::System32(L"netsh.exe") + L"\" advfirewall firewall " + args);
        Log(L"netsh %s: %d", args.c_str(), r.code);
    }

    void OpenFirewall(int port)
    {
        Netsh(std::wstring(L"delete rule name=\"") + kFirewallRule + L"\"");
        Netsh(std::wstring(L"add rule name=\"") + kFirewallRule + L"\" dir=in action=allow protocol=TCP localport=" + std::to_wstring(port) +
              L" program=\"" + paths::InstalledExe() + L"\" enable=yes profile=any");
    }

    std::wstring ConfigureWakeOnLan()
    {
        std::wstring out = RunPowerShell(LR"PS(
$ErrorActionPreference = 'SilentlyContinue'
$nics = Get-NetAdapter -Physical | Where-Object { $_.NdisPhysicalMedium -eq 14 }
if (-not $nics) { 'NONE'; exit }
foreach ($n in $nics) {
  $done = @()
  foreach ($kw in '*WakeOnMagicPacket', 'S5WakeOnLan', '*ModernStandbyWoLMagicPacket') {
    $p = Get-NetAdapterAdvancedProperty -Name $n.Name -RegistryKeyword $kw
    if ($p) {
      Set-NetAdapterAdvancedProperty -Name $n.Name -RegistryKeyword $kw -RegistryValue 1 -NoRestart
      $done += $p.DisplayName
    }
  }
  Set-NetAdapterPowerManagement -Name $n.Name -WakeOnMagicPacket Enabled -NoRestart
  powercfg /deviceenablewake "$($n.InterfaceDescription)" | Out-Null
  Restart-NetAdapter -Name $n.Name
  $ip = (Get-NetIPAddress -InterfaceIndex $n.ifIndex -AddressFamily IPv4 | Select-Object -First 1).IPAddress
  @('NIC', $n.InterfaceDescription, ($n.MacAddress -replace '-',':'), $ip, ($done -join ', ')) -join "`t"
})PS", 90'000);
        Log(L"wake-on-lan: %s", out.c_str());
        if (out == L"NONE") return T(S::WolNoWired);
        std::wstring text;
        for (size_t at = 0; at < out.size();)
        {
            size_t end = std::min(out.find(L'\n', at), out.size());
            std::wstring line = Trim(out.substr(at, end - at));
            at = end + 1;
            std::vector<std::wstring> f;
            for (size_t p = 0;;)
            {
                size_t t = line.find(L'\t', p);
                f.push_back(line.substr(p, t == std::wstring::npos ? t : t - p));
                if (t == std::wstring::npos) break;
                p = t + 1;
            }
            if (f.size() < 4 || f[0] != L"NIC") continue;
            f.resize(5);
            text += (text.empty() ? L"" : L"\n") + T(S::WolNic, { f[1], f[2], f[3].empty() ? L"—" : f[3], f[4].empty() ? T(S::WolGeneric) : f[4] });
        }
        return text.empty() ? T(S::WolManual) : text;
    }

    void CopyExe()
    {
        std::wstring from = paths::Exe(), to = paths::InstalledExe();
        if (IEquals(from, to)) return;
        for (int i = 0; !CopyFileW(from.c_str(), to.c_str(), FALSE); i++)
        {
            if (i >= 20) throw Error(to + L": " + WinError(GetLastError()));
            Sleep(300);
        }
    }

    void DeleteLater(const std::wstring& command)
    {
        StartDetached(L"\"" + paths::System32(L"cmd.exe") + L"\" /d /c \"\"" + paths::System32(L"ping.exe") + L"\" -n 4 127.0.0.1 >nul & " + command + L"\"");
    }
}

static int StartAgain()
{
    SHELLEXECUTEINFOW e = { sizeof(e) };
    std::wstring exe = paths::InstalledExe();
    e.fMask = SEE_MASK_NOASYNC;
    e.lpVerb = L"runas";
    e.lpFile = exe.c_str();
    e.lpParameters = L"--start";
    e.nShow = SW_SHOWNORMAL;
    return ShellExecuteExW(&e) ? 0 : 1;
}

int Start()
{
    LoadUiLang();
    try { StartServiceNow(); return 0; }
    catch (const Error& e) { ui::Message(L"A/Part", e.text, ui::Icon::Error); return 1; }
}

int FirstRun()
{
    if (IEquals(paths::Exe(), paths::InstalledExe())) return ServiceExists(true) ? StartAgain() : RunTray();

    LoadUiLang();
    Lang lang = UiLang();
    if (!UiLangSaved())
    {
        if (!ui::ChooseLanguage(lang)) return 1;
        SetUiLang(lang);
    }

    Bytes mine, installed;
    if (ServiceExists() && ReadFileBytes(paths::InstalledExe(), installed) && ReadFileBytes(paths::Exe(), mine) && mine == installed)
    {
        if (ServiceExists(true)) return StartAgain();
        ui::Message(T(S::AlreadyInstalledTitle), T(S::AlreadyInstalled));
        return 0;
    }

    wchar_t dir[MAX_PATH + 1] = {}, guid[40] = {};
    GetTempPathW(ARRAYSIZE(dir), dir);
    GUID id;
    CoCreateGuid(&id);
    StringFromGUID2(id, guid, ARRAYSIZE(guid));
    std::wstring tmp = std::wstring(dir) + L"APart-setup-" + std::wstring(guid + 1, 36) + L".exe";
    if (!CopyFileW(paths::Exe().c_str(), tmp.c_str(), FALSE))
    {
        ui::Message(T(S::InstallFailed), T(S::PrepareFailed, { WinError(GetLastError()) }), ui::Icon::Error);
        return 1;
    }
    std::wstring args = L"--install --lang " + Wide(Info(lang).code);
    SHELLEXECUTEINFOW e = { sizeof(e) };
    e.fMask = SEE_MASK_NOASYNC;
    e.lpVerb = L"runas";
    e.lpFile = tmp.c_str();
    e.lpParameters = args.c_str();
    e.nShow = SW_SHOWNORMAL;
    if (ShellExecuteExW(&e)) return 0;
    DeleteFileW(tmp.c_str());
    ui::Message(T(S::NeedAdminTitle), T(S::NeedAdmin), ui::Icon::Warning);
    return 1;
}

int Install()
{
    if (!IsUserAnAdmin()) { ui::Message(T(S::NeedAdminTitle), T(S::NeedAdmin), ui::Icon::Error); return 1; }
    const bool update = ServiceExists();
    std::wstring failure, notes, wol;
    Config cfg;
    ui::Progress(T(S::Installing), T(S::InstallingNote), [&] {
        CoInitializeEx(nullptr, COINIT_MULTITHREADED);
        try
        {
            StopService();
            KillOtherInstances();
            CreateDirectoryW(paths::InstallDir().c_str(), nullptr);
            CopyExe();
            DeleteFileW((paths::InstallDir() + L"\\APartVideo.dll").c_str());

            Config::LockDownDataDir();
            cfg = Config::Load();
            if (!cfg.HasCode()) cfg.code = Config::NewCode();
            if (!cfg.Save()) throw Error(paths::ConfigFile() + L": " + WinError(GetLastError()));
            SaveUiLang(UiLang());

            OpenFirewall(cfg.port);
            RegisterService(cfg.port);

            RegSet(HKEY_LOCAL_MACHINE, L"SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Policies\\System", L"SoftwareSASGeneration", 3);
            if (!update)
            {
                RegSet(HKEY_LOCAL_MACHINE, L"SYSTEM\\CurrentControlSet\\Control\\Session Manager\\Power", L"HiberbootEnabled", (DWORD)0);
                wol = ConfigureWakeOnLan();
            }

            try { certs::Install(); }
            catch (const Error& e) { Log(L"certificate: %s", e.text.c_str()); }
            std::wstring vddError = vdd::Install(), menuError = modern_menu::Install();
            notes = (menuError.empty() ? T(S::MenuItemOk) : T(S::MenuItemClassic, { menuError })) + L"\n\n" +
                    (vddError.empty() ? T(S::VddOk) : T(S::VddFail, { vddError }));
            StartServiceNow();
            Log(update ? L"updated to %s" : L"installed %s", kVersion);
        }
        catch (const Error& e)
        {
            failure = e.text;
            Log(L"install failed: %s", e.text.c_str());
            if (update) try { StartServiceNow(); } catch (const Error&) {}
        }
        CoUninitialize();
    });

    if (!failure.empty()) ui::Message(T(S::InstallFailed), failure, ui::Icon::Error);
    else if (update) ui::Message(T(S::UpdatedTitle, { kVersion }), T(S::Updated) + L"\n\n" + notes);
    else
    {
        SetClipboard(Wide(cfg.code));
        ui::Message(T(S::InstalledTitle), T(S::Installed, { Wide(cfg.code), std::to_wstring(cfg.port) }) + L"\n\n" + notes + L"\n\n" +
                                              T(S::WolHeader) + L"\n" + wol + L"\n\n" + T(S::FastStartupOff));
    }
    if (Lower(paths::FileName(paths::Exe())).starts_with(L"apart-setup-")) DeleteLater(L"del /f /q \"" + paths::Exe() + L"\"");
    return failure.empty() ? 0 : 1;
}

void PublishPort(int port)
{
    OpenFirewall(port);
    ServiceHandle scm(OpenSCManagerW(nullptr, nullptr, SC_MANAGER_CONNECT));
    ServiceHandle s(scm ? OpenServiceW(scm, kServiceName, SERVICE_CHANGE_CONFIG) : nullptr);
    if (s) DescribeService(s, port);
}

int Uninstall()
{
    if (!IsUserAnAdmin()) { ui::Message(T(S::NeedAdminTitle), T(S::NeedAdmin), ui::Icon::Error); return 1; }
    StopService();
    DeleteServiceNow();
    KillOtherInstances();
    Netsh(std::wstring(L"delete rule name=\"") + kFirewallRule + L"\"");
    classic_menu::Set(false);
    modern_menu::Uninstall();
    vdd::Uninstall();
    certs::Remove();
    RegDeleteTreeW(HKEY_LOCAL_MACHINE, L"SOFTWARE\\APart");
    ui::Message(T(S::UninstalledTitle), T(S::Uninstalled));
    DeleteLater(L"rmdir /s /q \"" + paths::InstallDir() + L"\" & rmdir /s /q \"" + paths::DataDir() + L"\"");
    return 0;
}
