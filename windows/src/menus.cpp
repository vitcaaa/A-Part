#include "menus.h"
#include "i18n.h"
#include "resources.h"
#include <tlhelp32.h>

static constexpr wchar_t kFlagKey[] = L"SOFTWARE\\APart";

namespace modern_menu
{
    static constexpr wchar_t kPackage[] = L"APart.Remote";

    static std::wstring DllPath() { return paths::InstallDir() + L"\\APartMenu.dll"; }
    static std::wstring MsixPath() { return paths::InstallDir() + L"\\APartMenu.msix"; }

    bool Enabled() { return RegDword(HKEY_LOCAL_MACHINE, kFlagKey, L"ModernMenu", 0) == 1; }
    static void SetFlag(bool on) { RegSet(HKEY_LOCAL_MACHINE, kFlagKey, L"ModernMenu", (DWORD)on); }

    static void RemovePackage()
    {
        RunPowerShell(std::wstring(L"Get-AppxPackage -Name ") + kPackage + L" | Remove-AppxPackage");
    }

    static void UnloadDll()
    {
        Handle procs(CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0));
        PROCESSENTRY32W p = { sizeof(p) };
        if (!procs) return;
        for (BOOL ok = Process32FirstW(procs.get(), &p); ok; ok = Process32NextW(procs.get(), &p))
        {
            if (!IEquals(p.szExeFile, L"dllhost.exe")) continue;
            Handle mods(CreateToolhelp32Snapshot(TH32CS_SNAPMODULE, p.th32ProcessID));
            MODULEENTRY32W m = { sizeof(m) };
            if (!mods) continue;
            for (BOOL more = Module32FirstW(mods.get(), &m); more; more = Module32NextW(mods.get(), &m))
            {
                if (!IEquals(m.szExePath, DllPath())) continue;
                Handle h(OpenProcess(PROCESS_TERMINATE | SYNCHRONIZE, FALSE, p.th32ProcessID));
                if (h && TerminateProcess(h.get(), 0)) WaitForSingleObject(h.get(), 3000);
                break;
            }
        }
    }

    static void Extract(int res, const std::wstring& path)
    {
        auto data = Resource(res);
        for (int i = 0; !WriteFileBytes(path, data.data(), data.size()); i++)
        {
            if (i >= 20) throw Error(path + L": " + WinError(GetLastError()));
            Sleep(300);
        }
    }

    std::wstring Install()
    {
        if (Resource(RES_MENU_MSIX).empty()) { SetFlag(false); return T(S::MenuNotBundled); }
        try
        {
            RemovePackage();
            UnloadDll();
            Extract(RES_MENU_DLL, DllPath());
            Extract(RES_MENU_MSIX, MsixPath());
            std::wstring out = RunPowerShell(L"Add-AppxPackage -Path '" + MsixPath() + L"' -ExternalLocation '" + paths::InstallDir() +
                L"' -ForceApplicationShutdown -ForceUpdateFromAnyVersion; if (Get-AppxPackage -Name " + kPackage + L") { 'APART-OK' }");
            bool ok = out.find(L"APART-OK") != std::wstring::npos;
            SetFlag(ok);
            Log(L"modern menu: %s", ok ? L"ok" : out.c_str());
            return ok ? L"" : out.empty() ? L"Add-AppxPackage" : out.substr(0, 200);
        }
        catch (const Error& e)
        {
            SetFlag(false);
            Log(L"modern menu failed: %s", e.text.c_str());
            return e.text;
        }
    }

    void Uninstall()
    {
        RemovePackage();
        UnloadDll();
    }
}

namespace classic_menu
{
    static constexpr wchar_t kKey[] = L"Software\\Classes\\*\\shell\\APart.SendToPhone";

    void Set(bool on)
    {
        if (!on) { RegDeleteTreeW(HKEY_CURRENT_USER, kKey); return; }
        std::wstring exe = L"\"" + paths::Exe() + L"\"";
        RegSet(HKEY_CURRENT_USER, kKey, L"MUIVerb", T(S::SendToPhone));
        RegSet(HKEY_CURRENT_USER, kKey, L"Icon", exe + L",0");
        RegSet(HKEY_CURRENT_USER, kKey, L"MultiSelectModel", L"Player");
        RegSet(HKEY_CURRENT_USER, std::wstring(kKey) + L"\\command", L"", exe + L" --send \"%1\"");
    }
}
