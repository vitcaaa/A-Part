#include "ui.h"
#include "resources.h"
#include <commctrl.h>

#pragma comment(lib, "comctl32.lib")

namespace ui
{
    HICON AppIcon(int size)
    {
        HICON icon = nullptr;
        LoadIconWithScaleDown(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP), size, size, &icon);
        return icon;
    }

    static TASKDIALOGCONFIG Base(const std::wstring& title, const std::wstring& text, Icon icon)
    {
        static HICON app = AppIcon(GetSystemMetrics(SM_CXICON));
        TASKDIALOGCONFIG c = { sizeof(c) };
        c.hInstance = GetModuleHandleW(nullptr);
        c.dwFlags = TDF_SIZE_TO_CONTENT;
        c.pszWindowTitle = L"A/Part";
        c.pszMainInstruction = title.c_str();
        c.pszContent = text.c_str();
        if (icon == Icon::App) { c.dwFlags |= TDF_USE_HICON_MAIN; c.hMainIcon = app; }
        else c.pszMainIcon = icon == Icon::Warning ? TD_WARNING_ICON : TD_ERROR_ICON;
        c.pfCallback = [](HWND h, UINT note, WPARAM, LPARAM, LONG_PTR) -> HRESULT {
            if (note == TDN_CREATED) SetForegroundWindow(h);
            return S_OK;
        };
        return c;
    }

    void Message(const std::wstring& title, const std::wstring& text, Icon icon)
    {
        auto c = Base(title, text, icon);
        c.dwFlags |= TDF_ALLOW_DIALOG_CANCELLATION;
        c.dwCommonButtons = TDCBF_OK_BUTTON;
        TaskDialogIndirect(&c, nullptr, nullptr, nullptr);
    }

    bool Ask(const std::wstring& title, const std::wstring& text, Icon icon)
    {
        auto c = Base(title, text, icon);
        c.dwFlags |= TDF_ALLOW_DIALOG_CANCELLATION;
        c.dwCommonButtons = TDCBF_YES_BUTTON | TDCBF_NO_BUTTON;
        c.nDefaultButton = IDNO;
        int pressed = 0;
        return SUCCEEDED(TaskDialogIndirect(&c, &pressed, nullptr, nullptr)) && pressed == IDYES;
    }

    namespace
    {
        struct NumberDialog
        {
            const std::wstring &title, &text, &note, &button;
            int value, min, max;
            HWND window = nullptr, heading = nullptr, hint = nullptr, edit = nullptr, about = nullptr, ok = nullptr, cancel = nullptr, icon = nullptr;
            HFONT body = nullptr, large = nullptr;
            HICON image = nullptr;
            int footer = 0;

            enum { IdEdit = 100 };

            int Entered() const
            {
                wchar_t s[16] = {};
                GetWindowTextW(edit, s, ARRAYSIZE(s));
                wchar_t* end = s;
                const long n = wcstol(s, &end, 10);
                return *s && !*end && n >= min && n <= max ? (int)n : -1;
            }

            HWND Child(const wchar_t* cls, const std::wstring& s, DWORD style, HFONT font, int id = -1, DWORD ex = 0)
            {
                HWND h = CreateWindowExW(ex, cls, s.c_str(), WS_CHILD | WS_VISIBLE | style, 0, 0, 0, 0, window, (HMENU)(INT_PTR)id, GetModuleHandleW(nullptr), nullptr);
                SendMessageW(h, WM_SETFONT, (WPARAM)font, FALSE);
                return h;
            }

            void Layout()
            {
                const UINT dpi = GetDpiForWindow(window);
                auto px = [&](int v) { return MulDiv(v, dpi, 96); };
                NONCLIENTMETRICSW m = { sizeof(m) };
                SystemParametersInfoForDpi(SPI_GETNONCLIENTMETRICS, sizeof(m), &m, 0, dpi);
                HFONT oldBody = std::exchange(body, CreateFontIndirectW(&m.lfMessageFont));
                m.lfMessageFont.lfHeight = -px(16);
                HFONT oldLarge = std::exchange(large, CreateFontIndirectW(&m.lfMessageFont));
                HICON oldImage = std::exchange(image, AppIcon(px(32)));
                for (HWND h : { hint, edit, about, ok, cancel }) SendMessageW(h, WM_SETFONT, (WPARAM)body, FALSE);
                SendMessageW(heading, WM_SETFONT, (WPARAM)large, FALSE);
                SendMessageW(icon, STM_SETICON, (WPARAM)image, 0);
                if (oldBody) DeleteObject(oldBody);
                if (oldLarge) DeleteObject(oldLarge);
                if (oldImage) DestroyIcon(oldImage);

                HDC dc = GetDC(window);
                auto size = [&](HFONT font, const std::wstring& s, int width) {
                    RECT r = { 0, 0, width, 0 };
                    HGDIOBJ old = SelectObject(dc, font);
                    DrawTextW(dc, s.c_str(), -1, &r, DT_CALCRECT | DT_NOPREFIX | (width ? DT_WORDBREAK : DT_SINGLELINE));
                    SelectObject(dc, old);
                    return SIZE{ r.right, r.bottom };
                };
                const int pad = px(11), left = px(10 + 32 + 10), width = px(340);
                int y = pad;
                auto place = [&](HWND h, int x, int top, int w, int height) { SetWindowPos(h, nullptr, x, top, w, height, SWP_NOZORDER | SWP_NOACTIVATE); };
                auto label = [&](HWND h, HFONT font, const std::wstring& s, int gap) {
                    const int height = size(font, s, width).cy;
                    place(h, left, y, width, height);
                    y += height + gap;
                };
                place(icon, px(10), pad, px(32), px(32));
                label(heading, large, title, px(10));
                label(hint, body, text, px(8));
                const int field = size(body, L"0", 0).cy + px(8);
                place(edit, left, y, px(110), field);
                y += field + px(12);
                label(about, body, note, px(14));
                footer = y;
                const int height = px(23);
                auto wide = [&](const std::wstring& s) { return std::max(px(75), (int)size(body, s, 0).cx + px(24)); };
                const int total = left + width + pad, second = wide(T(S::Cancel)), first = wide(button);
                place(cancel, total - pad - second, y + px(10), second, height);
                place(ok, total - pad - second - px(8) - first, y + px(10), first, height);
                y += height + px(20);
                ReleaseDC(window, dc);

                RECT r = { 0, 0, total, y };
                AdjustWindowRectExForDpi(&r, (DWORD)GetWindowLongW(window, GWL_STYLE), FALSE, (DWORD)GetWindowLongW(window, GWL_EXSTYLE), dpi);
                SetWindowPos(window, nullptr, 0, 0, r.right - r.left, r.bottom - r.top, SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
                InvalidateRect(window, nullptr, TRUE);
            }

            void Create()
            {
                SetWindowTextW(window, L"A/Part");
                icon = Child(L"STATIC", L"", SS_ICON | SS_REALSIZECONTROL, nullptr);
                heading = Child(L"STATIC", title, SS_NOPREFIX, nullptr);
                hint = Child(L"STATIC", text, SS_NOPREFIX, nullptr);
                edit = Child(L"EDIT", std::to_wstring(value), WS_TABSTOP | ES_NUMBER | ES_AUTOHSCROLL, nullptr, IdEdit, WS_EX_CLIENTEDGE);
                about = Child(L"STATIC", note, SS_NOPREFIX, nullptr);
                ok = Child(L"BUTTON", button, WS_TABSTOP | BS_DEFPUSHBUTTON, nullptr, IDOK);
                cancel = Child(L"BUTTON", T(S::Cancel), WS_TABSTOP, nullptr, IDCANCEL);
                SendMessageW(edit, EM_SETLIMITTEXT, std::to_wstring(max).size(), 0);
                Layout();
                MONITORINFO mi = { sizeof(mi) };
                GetMonitorInfoW(MonitorFromWindow(window, MONITOR_DEFAULTTOPRIMARY), &mi);
                RECT r;
                GetWindowRect(window, &r);
                SetWindowPos(window, nullptr, (mi.rcWork.left + mi.rcWork.right - (r.right - r.left)) / 2, (mi.rcWork.top + mi.rcWork.bottom - (r.bottom - r.top)) / 2,
                             0, 0, SWP_NOSIZE | SWP_NOZORDER);
                SetForegroundWindow(window);
                SetFocus(edit);
                SendMessageW(edit, EM_SETSEL, 0, -1);
            }

            static INT_PTR CALLBACK Proc(HWND h, UINT m, WPARAM w, LPARAM l)
            {
                auto* d = (NumberDialog*)GetWindowLongPtrW(h, DWLP_USER);
                switch (m)
                {
                case WM_INITDIALOG:
                    SetWindowLongPtrW(h, DWLP_USER, l);
                    d = (NumberDialog*)l;
                    d->window = h;
                    d->Create();
                    return FALSE;
                case WM_DPICHANGED:
                    if (d) d->Layout();
                    return FALSE;
                case WM_CTLCOLORSTATIC:
                    SetTextColor((HDC)w, d && (HWND)l == d->heading ? RGB(0, 51, 153) : RGB(0, 0, 0));
                    SetBkColor((HDC)w, RGB(255, 255, 255));
                    return (INT_PTR)GetStockObject(WHITE_BRUSH);
                case WM_ERASEBKGND:
                {
                    RECT r;
                    GetClientRect(h, &r);
                    RECT top = r, line = r;
                    top.bottom = line.top = d ? d->footer : r.bottom;
                    line.bottom = line.top + 1;
                    FillRect((HDC)w, &r, GetSysColorBrush(COLOR_BTNFACE));
                    FillRect((HDC)w, &top, (HBRUSH)GetStockObject(WHITE_BRUSH));
                    FillRect((HDC)w, &line, GetSysColorBrush(COLOR_3DLIGHT));
                    SetWindowLongPtrW(h, DWLP_MSGRESULT, TRUE);
                    return TRUE;
                }
                case WM_COMMAND:
                    if (LOWORD(w) == IdEdit && HIWORD(w) == EN_CHANGE && d) EnableWindow(d->ok, d->Entered() > 0);
                    else if (LOWORD(w) == IDCANCEL) EndDialog(h, IDCANCEL);
                    else if (LOWORD(w) == IDOK && d && d->Entered() > 0)
                    {
                        d->value = d->Entered();
                        EndDialog(h, IDOK);
                    }
                    return TRUE;
                }
                return FALSE;
            }
        };
    }

    bool AskNumber(const std::wstring& title, const std::wstring& text, const std::wstring& note, const std::wstring& button, int& value, int min, int max)
    {
        struct { DLGTEMPLATE t; WORD menu, cls, caption; } dialog = { { WS_POPUP | WS_CAPTION | WS_SYSMENU | DS_MODALFRAME, 0, 0, 0, 0, 0, 0 }, 0, 0, 0 };
        NumberDialog d{ title, text, note, button, value, min, max };
        const bool ok = DialogBoxIndirectParamW(GetModuleHandleW(nullptr), &dialog.t, nullptr, NumberDialog::Proc, (LPARAM)&d) == IDOK;
        if (d.body) DeleteObject(d.body);
        if (d.large) DeleteObject(d.large);
        if (d.image) DestroyIcon(d.image);
        if (ok) value = d.value;
        return ok;
    }

    bool ChooseLanguage(Lang& current)
    {
        std::wstring all;
        for (auto& l : Languages()) all += (all.empty() ? L"" : L"\n") + T(l.lang, S::ChooseLanguage);
        std::vector<TASKDIALOG_BUTTON> buttons;
        for (auto& l : Languages()) buttons.push_back({ 100 + (int)l.lang, l.name });
        const std::wstring title = L"A/Part";
        auto c = Base(title, all, Icon::App);
        c.dwFlags |= TDF_ALLOW_DIALOG_CANCELLATION | TDF_USE_COMMAND_LINKS;
        c.pButtons = buttons.data();
        c.cButtons = (UINT)buttons.size();
        c.nDefaultButton = 100 + (int)current;
        int pressed = 0;
        if (FAILED(TaskDialogIndirect(&c, &pressed, nullptr, nullptr)) || pressed < 100) return false;
        current = (Lang)(pressed - 100);
        return true;
    }

    void Progress(const std::wstring& title, const std::wstring& text, std::function<void()> work)
    {
        struct State { std::function<void()> work; std::atomic<bool> done{ false }; std::thread thread; } st;
        st.work = std::move(work);
        auto c = Base(title, text, Icon::App);
        c.dwFlags |= TDF_SHOW_MARQUEE_PROGRESS_BAR;
        c.dwCommonButtons = TDCBF_CLOSE_BUTTON;
        c.lpCallbackData = (LONG_PTR)&st;
        c.pfCallback = [](HWND h, UINT note, WPARAM, LPARAM, LONG_PTR data) -> HRESULT {
            auto* s = (State*)data;
            if (note == TDN_CREATED)
            {
                SetForegroundWindow(h);
                SendMessageW(h, TDM_SET_PROGRESS_BAR_MARQUEE, TRUE, 0);
                SendMessageW(h, TDM_ENABLE_BUTTON, IDCLOSE, FALSE);
                s->thread = std::thread([s, h] {
                    s->work();
                    s->done = true;
                    PostMessageW(h, TDM_ENABLE_BUTTON, IDCLOSE, TRUE);
                    PostMessageW(h, TDM_CLICK_BUTTON, IDCLOSE, 0);
                });
            }
            else if (note == TDN_BUTTON_CLICKED && !s->done) return S_FALSE;
            return S_OK;
        };
        if (FAILED(TaskDialogIndirect(&c, nullptr, nullptr, nullptr)) && !st.thread.joinable()) st.work();
        if (st.thread.joinable()) st.thread.join();
    }
}
