#include "agent.h"
#include "file_sender.h"
#include "i18n.h"
#include "installer.h"
#include "screen_lock.h"
#include "service.h"
#include "tray.h"
#include <shellapi.h>

#pragma comment(lib, "user32.lib")
#pragma comment(lib, "gdi32.lib")
#pragma comment(lib, "advapi32.lib")
#pragma comment(lib, "shell32.lib")
#pragma comment(lib, "ole32.lib")
#pragma comment(lib, "ws2_32.lib")

static LONG WINAPI OnCrash(EXCEPTION_POINTERS* e)
{
    auto* at = (uint8_t*)e->ExceptionRecord->ExceptionAddress;
    Log(L"CRASH %08X at APart+0x%llX", e->ExceptionRecord->ExceptionCode, (uint64_t)(at - (uint8_t*)GetModuleHandleW(nullptr)));
    return EXCEPTION_EXECUTE_HANDLER;
}

int WINAPI wWinMain(HINSTANCE, HINSTANCE, PWSTR, int)
{
    SetDefaultDllDirectories(LOAD_LIBRARY_SEARCH_SYSTEM32);
    SetUnhandledExceptionFilter(OnCrash);
    int count = 0;
    LPWSTR* raw = CommandLineToArgvW(GetCommandLineW(), &count);
    std::vector<std::wstring> args(raw + std::min(count, 1), raw + count);
    LocalFree(raw);

    std::wstring mode = args.empty() ? L"" : Lower(args[0]);
    if (mode == L"--service") return RunService();
    if (mode == L"--agent") return RunAgent();
    if (mode == L"--tray") return RunTray();
    if (mode == L"--send") return SendFiles({ args.begin() + 1, args.end() });
    if (mode == L"--locktest") return ScreenLock::SelfTest(args.size() > 1 ? args[1] : L"");
    if (mode == L"--start") return Start();
    if (mode == L"--install" || mode == L"--uninstall")
    {
        LoadUiLang();
        Lang l;
        if (args.size() > 2 && Lower(args[1]) == L"--lang" && ParseLang(Utf8(args[2]), l)) SetUiLang(l);
        return mode == L"--install" ? Install() : Uninstall();
    }
    return FirstRun();
}
