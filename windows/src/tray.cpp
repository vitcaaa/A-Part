#include "tray.h"
#include "json.h"
#include "menus.h"
#include "pipe_io.h"
#include "ui.h"
#include <shellapi.h>

namespace
{
    constexpr UINT kIconMessage = WM_APP + 1, kStatusMessage = WM_APP + 2;
    enum Command : UINT { CmdCode = 1, CmdWol, CmdKick, CmdNewCode, CmdPort, CmdUninstall, CmdForbidLock, CmdQuit, CmdLanguage = 100 };

    struct Status
    {
        bool alive = false, connected = false, lockForbidden = false;
        std::wstring device, ip, lastUpload;
        int port = 0, uploads = 0;
    };

    struct Tray
    {
        HWND window = nullptr;
        NOTIFYICONDATAW icon = { sizeof(icon) };
        UINT taskbarCreated = 0;
        Status status;
        bool first = true, dialog = false;
        int uploads = -1;
        bool modernMenu = modern_menu::Enabled();
        int menuOn = -1;

        void AddIcon()
        {
            Shell_NotifyIconW(NIM_ADD, &icon);
            icon.uVersion = NOTIFYICON_VERSION_4;
            Shell_NotifyIconW(NIM_SETVERSION, &icon);
        }

        void Balloon(const std::wstring& text)
        {
            NOTIFYICONDATAW n = icon;
            n.uFlags = NIF_INFO;
            n.dwInfoFlags = NIIF_USER | NIIF_LARGE_ICON;
            n.hBalloonIcon = ui::AppIcon(GetSystemMetrics(SM_CXICON));
            wcscpy_s(n.szInfoTitle, L"A/Part");
            wcsncpy_s(n.szInfo, text.c_str(), _TRUNCATE);
            Shell_NotifyIconW(NIM_MODIFY, &n);
            if (n.hBalloonIcon) DestroyIcon(n.hBalloonIcon);
        }

        void SetMenu(bool on)
        {
            if (modernMenu) on = false;
            if (menuOn == (int)on) return;
            classic_menu::Set(on);
            menuOn = on;
        }

        void Update(const Status& s)
        {
            Status old = std::exchange(status, s);
            SetMenu(s.connected);
            if (!s.alive) return;
            if (!first && s.connected != old.connected)
                Balloon(s.connected ? T(S::BalloonConnected, { s.device, s.ip }) : T(S::BalloonDisconnected));
            first = false;
            if (uploads >= 0 && s.uploads > uploads) Balloon(T(S::BalloonFile, { s.lastUpload }));
            uploads = s.uploads;
        }

        void ShowMenu(int x, int y)
        {
            HMENU m = CreatePopupMenu(), langs = CreatePopupMenu();
            auto item = [&](UINT id, S text, bool on = true) { AppendMenuW(m, MF_STRING | (on ? 0 : MF_GRAYED), id, T(text).c_str()); };
            auto line = [&] { AppendMenuW(m, MF_SEPARATOR, 0, nullptr); };
            std::wstring header = !status.alive ? T(S::TrayNoService)
                                : status.connected ? T(S::TrayConnected, { status.device, status.ip })
                                                   : T(S::TrayWaiting, { std::to_wstring(status.port) });
            for (size_t i = 0; (i = header.find(L'&', i)) != std::wstring::npos; i += 2) header.insert(i, 1, L'&');
            AppendMenuW(m, MF_STRING | MF_GRAYED, 0, header.c_str());
            line();
            item(CmdCode, S::TrayCode);
            item(CmdWol, S::TrayWol);
            line();
            item(CmdKick, S::TrayKick, status.connected);
            item(CmdNewCode, S::TrayNewCode);
            item(CmdPort, S::TrayPort);
            AppendMenuW(m, MF_STRING | (status.lockForbidden ? MF_CHECKED : 0) | (status.alive ? 0 : MF_GRAYED), CmdForbidLock, T(S::TrayForbidLock).c_str());
            line();
            for (auto& l : Languages())
                AppendMenuW(langs, MF_STRING | (l.lang == UiLang() ? MF_CHECKED : 0), CmdLanguage + (UINT)l.lang, l.name);
            AppendMenuW(m, MF_POPUP, (UINT_PTR)langs, T(S::TrayLanguage).c_str());
            line();
            item(CmdUninstall, S::TrayUninstall);
            item(CmdQuit, S::TrayQuit);
            SetForegroundWindow(window);
            UINT cmd = TrackPopupMenuEx(m, TPM_RETURNCMD | TPM_NONOTIFY | TPM_RIGHTBUTTON, x, y, window, nullptr);
            DestroyMenu(m);
            if (cmd) Run(cmd);
        }

        void Run(UINT cmd)
        {
            if (dialog) return;
            dialog = true;
            if (cmd == CmdCode) ShowCode();
            else if (cmd == CmdWol) ShowWol();
            else if (cmd == CmdKick) pipeio::Query("kick");
            else if (cmd == CmdNewCode) NewCode();
            else if (cmd == CmdPort) ChangePort();
            else if (cmd == CmdForbidLock) ForbidLock(!status.lockForbidden);
            else if (cmd == CmdUninstall) Remove();
            else if (cmd == CmdQuit) Quit();
            else if (cmd >= CmdLanguage) ChangeLanguage((Lang)(cmd - CmdLanguage));
            dialog = false;
        }

        static bool Ask(const char* cmd, Json& out)
        {
            if (Json::Parse(pipeio::Query(cmd), out) && out.type == Json::Object) return true;
            ui::Message(L"A/Part", T(S::ServiceSilent), ui::Icon::Warning);
            return false;
        }

        void ShowCode()
        {
            Json r;
            if (!Ask("code", r)) return;
            std::wstring code = Wide(r.Str("code"));
            SetClipboard(code);
            ui::Message(T(S::CodeTitle), T(S::CodeText, { code, std::to_wstring((int)r.Num("port")) }));
        }

        void ShowWol()
        {
            Json r;
            if (!Ask("wol", r)) return;
            std::wstring text, mac, ip;
            if (auto* nics = r.Get("nics"))
                for (auto& n : nics->items)
                {
                    std::wstring nMac = Wide(n.Str("mac")), nIp = Wide(n.Str("ip"));
                    bool wired = n.Flag("wired");
                    text += L"• " + Wide(n.Str("name")) + L"\n   MAC " + nMac + (nIp.empty() ? L"" : L", IP " + nIp) + (wired ? L"" : T(S::WolWifi)) + L"\n";
                    if (wired && mac.empty()) { mac = nMac; ip = nIp; }
                }
            text += L"\n";
            if (!mac.empty()) { SetClipboard(mac); text += T(S::WolCopied, { mac }) + L"\n"; }
            text += T(S::WolText, { ip.empty() ? T(S::WolThisPc) : ip, std::to_wstring((int)r.Num("port")) });
            ui::Message(T(S::WolTitle), text);
        }

        void NewCode()
        {
            if (!ui::Ask(T(S::NewCodeAskTitle), T(S::NewCodeAsk), ui::Icon::Warning)) return;
            Json r;
            if (!Ask("newcode", r)) return;
            std::wstring code = Wide(r.Str("code"));
            if (code.empty()) { ui::Message(L"A/Part", T(S::NewCodeFailed), ui::Icon::Warning); return; }
            SetClipboard(code);
            ui::Message(T(S::NewCodeTitle), T(S::NewCodeText, { code }));
        }

        void ChangePort()
        {
            Json r;
            if (!Ask("code", r)) return;
            const int now = (int)r.Num("port");
            const std::wstring text = T(S::PortText, { L"1", std::to_wstring(kMaxPort), std::to_wstring(kDefaultPort) });
            for (int port = now;;)
            {
                if (!ui::AskNumber(T(S::PortTitle), text, T(S::PortNote), T(S::PortSave), port, 1, kMaxPort) || port == now) return;
                const std::wstring name = std::to_wstring(port);
                if (!Ask(("port " + std::to_string(port)).c_str(), r)) return;
                if (r.Flag("ok"))
                {
                    status.port = port;
                    ui::Message(T(S::PortDone, { name }), T(S::PortNote));
                    return;
                }
                if (r.Str("error") != "busy") { ui::Message(L"A/Part", T(S::PortFailed), ui::Icon::Warning); return; }
                ui::Message(T(S::PortBusyTitle, { name }), T(S::PortBusy), ui::Icon::Warning);
            }
        }

        void ForbidLock(bool on)
        {
            Json r;
            if (Ask(on ? "lock off" : "lock on", r) && r.Flag("ok")) status.lockForbidden = on;
        }

        void ChangeLanguage(Lang l)
        {
            Json r;
            if (!Ask((std::string("lang ") + Info(l).code).c_str(), r) || !r.Flag("ok")) return;
            SetUiLang(l);
            if (menuOn == 1) classic_menu::Set(true);
        }

        void Quit()
        {
            Json r;
            if (!Ask("quit", r) || !r.Flag("ok")) return;
            Shell_NotifyIconW(NIM_DELETE, &icon);
            classic_menu::Set(false);
            Sleep(10'000);
            AddIcon();
        }

        void Remove()
        {
            if (!ui::Ask(T(S::UninstallAskTitle), T(S::UninstallAsk), ui::Icon::Warning)) return;
            std::wstring exe = paths::InstalledExe();
            SHELLEXECUTEINFOW e = { sizeof(e) };
            e.lpVerb = L"runas";
            e.lpFile = exe.c_str();
            e.lpParameters = L"--uninstall";
            e.nShow = SW_SHOWNORMAL;
            ShellExecuteExW(&e);
        }
    };

    Tray* g_tray;

    LRESULT CALLBACK WindowProc(HWND h, UINT m, WPARAM w, LPARAM l)
    {
        auto& t = *g_tray;
        if (m == t.taskbarCreated && m) { t.AddIcon(); return 0; }
        switch (m)
        {
        case kIconMessage:
            if (LOWORD(l) == WM_CONTEXTMENU) t.ShowMenu((short)LOWORD(w), (short)HIWORD(w));
            else if (LOWORD(l) == WM_LBUTTONDBLCLK) t.Run(CmdCode);
            return 0;
        case kStatusMessage:
        {
            std::unique_ptr<Status> s((Status*)l);
            t.Update(*s);
            return 0;
        }
        case WM_ENDSESSION: if (w) DestroyWindow(h); return 0;
        case WM_DESTROY:
            Shell_NotifyIconW(NIM_DELETE, &t.icon);
            classic_menu::Set(false);
            PostQuitMessage(0);
            return 0;
        }
        return DefWindowProcW(h, m, w, l);
    }

    void Poll(HWND window)
    {
        for (;; Sleep(2000))
        {
            auto s = std::make_unique<Status>();
            Json j;
            if (Json::Parse(pipeio::Query("status"), j) && j.type == Json::Object)
            {
                s->alive = true;
                s->connected = j.Flag("connected");
                s->lockForbidden = j.Flag("lockForbidden");
                s->device = Wide(j.Str("device"));
                s->ip = Wide(j.Str("ip"));
                s->port = (int)j.Num("port");
                s->uploads = (int)j.Num("uploads");
                s->lastUpload = Wide(j.Str("lastUpload"));
            }
            if (PostMessageW(window, kStatusMessage, 0, (LPARAM)s.get())) s.release();
        }
    }
}

int RunTray()
{
    Handle mutex(CreateMutexW(nullptr, TRUE, pipeio::TestName(L"Local\\APart.Tray").c_str()));
    if (GetLastError() == ERROR_ALREADY_EXISTS) return 0;
    CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
    LoadUiLang();
    static Tray tray;
    g_tray = &tray;
    tray.taskbarCreated = RegisterWindowMessageW(L"TaskbarCreated");

    WNDCLASSW wc = {};
    wc.lpfnWndProc = WindowProc;
    wc.hInstance = GetModuleHandleW(nullptr);
    wc.lpszClassName = L"APart.Tray";
    RegisterClassW(&wc);
    tray.window = CreateWindowExW(WS_EX_TOOLWINDOW, wc.lpszClassName, L"A/Part", WS_POPUP, 0, 0, 0, 0, nullptr, nullptr, wc.hInstance, nullptr);
    if (!tray.window) return 1;

    auto& i = tray.icon;
    i.hWnd = tray.window;
    i.uID = 1;
    i.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP | NIF_SHOWTIP;
    i.uCallbackMessage = kIconMessage;
    i.hIcon = ui::AppIcon(GetSystemMetrics(SM_CXSMICON));
    wcscpy_s(i.szTip, L"A/Part");
    tray.AddIcon();
    tray.SetMenu(false);
    std::thread(Poll, tray.window).detach();

    MSG m;
    while (GetMessageW(&m, nullptr, 0, 0) > 0) { TranslateMessage(&m); DispatchMessageW(&m); }
    return 0;
}
