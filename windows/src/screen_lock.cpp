#include "screen_lock.h"
#include "capture.h"
#include "config.h"
#include "crypto.h"
#include "gdiplus_init.h"
#include "i18n.h"
#include <cmath>
#include <future>
#include <set>
#include <sddl.h>
#include <wtsapi32.h>

#pragma comment(lib, "wtsapi32.lib")
#pragma comment(lib, "advapi32.lib")

using namespace Gdiplus;

namespace
{
    constexpr int kFailsBeforeCooldown = 5;
    constexpr UINT WM_SHOW_LOCK = WM_APP + 1, WM_HIDE_LOCK = WM_APP + 2, WM_LOCAL_KEY = WM_APP + 3, WM_CALL = WM_APP + 4;
    constexpr UINT_PTR kTimer = 1;

    struct LockError : Error { DWORD code; explicit LockError(DWORD c) : Error(L"SetWindowDisplayAffinity"), code(c) {} };

    std::vector<std::wstring> WallpaperCandidates()
    {
        std::vector<std::wstring> list;
        Handle token;
        DWORD session = 0;
        ProcessIdToSessionId(GetCurrentProcessId(), &session);
        if (!WTSQueryUserToken(session, token.put()) && !OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, token.put())) return list;
        BYTE buf[256];
        DWORD n = 0;
        if (!GetTokenInformation(token.get(), TokenUser, buf, sizeof(buf), &n)) return list;
        LPWSTR s = nullptr;
        if (!ConvertSidToStringSidW(((TOKEN_USER*)buf)->User.Sid, &s)) return list;
        std::wstring sid = s;
        LocalFree(s);
        std::wstring profile = RegString(HKEY_LOCAL_MACHINE, L"SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion\\ProfileList\\" + sid, L"ProfileImagePath");
        if (!profile.empty()) list.push_back(profile + L"\\AppData\\Roaming\\Microsoft\\Windows\\Themes\\TranscodedWallpaper");
        std::wstring wp = RegString(HKEY_USERS, sid + L"\\Control Panel\\Desktop", L"WallPaper");
        if (!wp.empty()) list.push_back(wp);
        return list;
    }

    std::unique_ptr<Bitmap> LoadWallpaper()
    {
        for (auto& path : WallpaperCandidates())
        {
            Bytes data;
            if (!ReadFileBytes(path, data) || data.empty()) continue;
            HGLOBAL g = GlobalAlloc(GMEM_MOVEABLE, data.size());
            if (!g) continue;
            memcpy(GlobalLock(g), data.data(), data.size());
            GlobalUnlock(g);
            IStream* stream = nullptr;
            if (FAILED(CreateStreamOnHGlobal(g, TRUE, &stream))) { GlobalFree(g); continue; }
            std::unique_ptr<Bitmap> bmp(Bitmap::FromStream(stream));
            stream->Release();
            if (bmp && bmp->GetLastStatus() == Ok && bmp->GetWidth() > 0) return bmp;
        }
        return nullptr;
    }

    void BlurLines(const uint32_t* src, uint32_t* dst, int len, int count, int r, int step, int lineStep)
    {
        int n = 2 * r + 1;
        auto mirror = [len](int i) { return i < 0 ? std::min(-i - 1, len - 1) : i >= len ? std::max(2 * len - i - 1, 0) : i; };
        for (int line = 0; line < count; line++)
        {
            const uint32_t* s = src + (size_t)line * lineStep;
            uint32_t* d = dst + (size_t)line * lineStep;
            int sb = 0, sg = 0, sr = 0;
            auto add = [&](uint32_t c, int k) { sb += k * (int)(c & 255); sg += k * (int)(c >> 8 & 255); sr += k * (int)(c >> 16 & 255); };
            for (int i = -r; i <= r; i++) add(s[(size_t)mirror(i) * step], 1);
            for (int i = 0; i < len; i++)
            {
                d[(size_t)i * step] = 0xFF000000u | (uint32_t)(sr / n) << 16 | (uint32_t)(sg / n) << 8 | (uint32_t)(sb / n);
                add(s[(size_t)mirror(i + r + 1) * step], 1);
                add(s[(size_t)mirror(i - r) * step], -1);
            }
        }
    }

    std::unique_ptr<Bitmap> MakeBackground(Bitmap* wallpaper, int w, int h)
    {
        auto bmp = std::make_unique<Bitmap>(w, h, PixelFormat32bppPARGB);
        Graphics g(bmp.get());
        if (!wallpaper)
        {
            LinearGradientBrush grad(Rect(0, 0, w, h), Color(28, 44, 72), Color(12, 14, 24), LinearGradientModeForwardDiagonal);
            g.FillRectangle(&grad, 0, 0, w, h);
        }
        else
        {
            float iw = (float)wallpaper->GetWidth(), ih = (float)wallpaper->GetHeight();
            float k = std::max(w / iw, h / ih), cw = w / k, ch = h / k;
            int sw = std::max(32, w / 8), sh = std::max(32, h / 8);
            std::vector<uint32_t> px((size_t)sw * sh), tmp(px.size());
            Bitmap tiny(sw, sh, sw * 4, PixelFormat32bppARGB, (BYTE*)px.data());
            {
                Graphics sg(&tiny);
                sg.SetInterpolationMode(InterpolationModeHighQualityBicubic);
                sg.SetPixelOffsetMode(PixelOffsetModeHighQuality);
                sg.DrawImage(wallpaper, RectF(0, 0, (float)sw, (float)sh), (iw - cw) / 2, (ih - ch) / 2, cw, ch, UnitPixel);
                sg.Flush(FlushIntentionSync);
            }
            int r = std::max(2, sw / 60);
            for (int i = 0; i < 3; i++)
            {
                BlurLines(px.data(), tmp.data(), sw, sh, r, 1, sw);
                BlurLines(tmp.data(), px.data(), sh, sw, r, sw, 1);
            }
            ImageAttributes flip;
            flip.SetWrapMode(WrapModeTileFlipXY);
            g.SetInterpolationMode(InterpolationModeHighQualityBicubic);
            g.SetPixelOffsetMode(PixelOffsetModeHighQuality);
            g.DrawImage(&tiny, Rect(0, 0, w, h), 0, 0, sw, sh, UnitPixel, &flip);
        }
        SolidBrush dim(Color(77, 0, 0, 0));
        g.FillRectangle(&dim, 0, 0, w, h);
        return bmp;
    }

    std::wstring PickFont(std::initializer_list<const wchar_t*> names)
    {
        for (auto n : names) if (FontFamily(n).IsAvailable()) return n;
        return *(names.end() - 1);
    }

    struct Fonts
    {
        std::wstring regular = PickFont({ L"Segoe UI Variable Display", L"Segoe UI" });
        std::wstring semibold = PickFont({ L"Segoe UI Variable Display Semibold", L"Segoe UI Semibold", L"Segoe UI" });
        std::wstring mono = PickFont({ L"Cascadia Mono", L"Consolas" });
    };

    void RoundRect(GraphicsPath& p, RectF r, float rad)
    {
        float d = rad * 2;
        p.AddArc(r.X, r.Y, d, d, 180, 90);
        p.AddArc(r.GetRight() - d, r.Y, d, d, 270, 90);
        p.AddArc(r.GetRight() - d, r.GetBottom() - d, d, d, 0, 90);
        p.AddArc(r.X, r.GetBottom() - d, d, d, 90, 90);
        p.CloseFigure();
    }

    class CursorHider
    {
        HMODULE dll_ = LoadLibraryExW(L"Magnification.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
        bool ready_ = false;

        bool Call(const char* name) { auto f = dll_ ? (BOOL(WINAPI*)())GetProcAddress(dll_, name) : nullptr; return f && f(); }
        bool Show(BOOL on) { auto f = dll_ ? (BOOL(WINAPI*)(BOOL))GetProcAddress(dll_, "MagShowSystemCursor") : nullptr; return f && f(on); }

    public:
        CursorHider()
        {
            ready_ = Call("MagInitialize");
            if (!ready_ || !Show(FALSE)) Log(L"screen lock: the cursor was not hidden");
        }
        ~CursorHider()
        {
            if (ready_) { Show(TRUE); Call("MagUninitialize"); }
            if (dll_) FreeLibrary(dll_);
        }
        void Again() { if (ready_) Show(FALSE); }
    };

    class InputBlocker
    {
        static inline InputBlocker* self = nullptr;
        std::thread thread_;
        DWORD tid_ = 0;
        HHOOK kb_ = nullptr, ms_ = nullptr;
        std::set<DWORD> passUp_;
        HWND target_;

        static LRESULT CALLBACK Keyboard(int code, WPARAM w, LPARAM l)
        {
            auto* k = (KBDLLHOOKSTRUCT*)l;
            if (code < 0 || k->dwExtraInfo == kInputTag) return CallNextHookEx(nullptr, code, w, l);
            if (k->flags & LLKHF_UP)
            {
                if (self && self->passUp_.erase(k->vkCode)) return CallNextHookEx(nullptr, code, w, l);
            }
            else if (self) PostMessageW(self->target_, WM_LOCAL_KEY, k->vkCode, 0);
            return 1;
        }

        static LRESULT CALLBACK Mouse(int code, WPARAM w, LPARAM l)
        {
            if (code >= 0 && ((MSLLHOOKSTRUCT*)l)->dwExtraInfo != kInputTag) return 1;
            return CallNextHookEx(nullptr, code, w, l);
        }

        void Install()
        {
            HMODULE m = GetModuleHandleW(nullptr);
            HHOOK kb = SetWindowsHookExW(WH_KEYBOARD_LL, Keyboard, m, 0);
            HHOOK ms = SetWindowsHookExW(WH_MOUSE_LL, Mouse, m, 0);
            if (!kb || !ms) Log(L"screen lock: hook failed: %s", WinError(GetLastError()).c_str());
            if (kb) { if (kb_) UnhookWindowsHookEx(kb_); kb_ = kb; }
            if (ms) { if (ms_) UnhookWindowsHookEx(ms_); ms_ = ms; }
        }

        void Loop(std::promise<void>& ready)
        {
            tid_ = GetCurrentThreadId();
            MSG m;
            PeekMessageW(&m, nullptr, 0, 0, PM_NOREMOVE);
            passUp_.clear();
            for (int vk = 1; vk < 256; vk++) if (GetAsyncKeyState(vk) & 0x8000) passUp_.insert(vk);
            self = this;
            Install();
            ready.set_value();
            UINT_PTR timer = SetTimer(nullptr, 0, 2000, nullptr);
            while (GetMessageW(&m, nullptr, 0, 0) > 0) if (m.message == WM_TIMER) Install();
            KillTimer(nullptr, timer);
            if (kb_) { UnhookWindowsHookEx(kb_); kb_ = nullptr; }
            if (ms_) { UnhookWindowsHookEx(ms_); ms_ = nullptr; }
            self = nullptr;
        }

    public:
        explicit InputBlocker(HWND target) : target_(target)
        {
            std::promise<void> ready;
            auto wait = ready.get_future();
            thread_ = std::thread([&] { Loop(ready); });
            wait.wait();
        }
        ~InputBlocker()
        {
            PostThreadMessageW(tid_, WM_QUIT, 0, 0);
            thread_.join();
        }
    };
}

struct ScreenLock::Impl
{
    ScreenLock* owner;
    std::function<std::string()> code;
    bool blockInput = true;

    std::mutex gate;
    std::atomic<bool> wanted{ false }, shown{ false };
    HWND sync = nullptr;
    std::thread thread;

    struct Window { HWND hwnd = nullptr; MonitorInfo mon; HDC dc = nullptr; HBITMAP bmp = nullptr; HGDIOBJ old = nullptr; };
    std::vector<std::unique_ptr<Window>> windows;
    std::vector<MonitorInfo> monitors;
    std::unique_ptr<Bitmap> wallpaper;
    std::unique_ptr<InputBlocker> blocker;
    std::unique_ptr<CursorHider> cursor;
    std::unique_ptr<Fonts> fonts;
    bool active = false;
    std::string typed;
    bool wrong = false;
    int fails = 0;
    ULONGLONG cooldownUntil = 0;
    int shownMinute = -1;
    int ticks = 0;

    static constexpr wchar_t kLockClass[] = L"APartLock", kSyncClass[] = L"APartLockSync";

    bool Cooldown() const { return GetTickCount64() < cooldownUntil; }

    void Start()
    {
        std::promise<void> ready;
        auto wait = ready.get_future();
        thread = std::thread([&] { UiThread(ready); });
        wait.wait();
    }

    void UiThread(std::promise<void>& ready)
    {
        CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
        EnsureGdiplus();
        fonts = std::make_unique<Fonts>();
        HINSTANCE inst = GetModuleHandleW(nullptr);
        WNDCLASSW wc = {};
        wc.lpfnWndProc = SyncProc; wc.hInstance = inst; wc.lpszClassName = kSyncClass;
        RegisterClassW(&wc);
        wc.lpfnWndProc = LockProc; wc.lpszClassName = kLockClass; wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
        RegisterClassW(&wc);
        sync = CreateWindowExW(0, kSyncClass, L"", 0, 0, 0, 0, 0, HWND_MESSAGE, nullptr, inst, this);
        ready.set_value();
        MSG m;
        while (GetMessageW(&m, nullptr, 0, 0) > 0) DispatchMessageW(&m);
        Hide();
        DestroyWindow(sync);
        CoUninitialize();
    }

    static LRESULT CALLBACK SyncProc(HWND h, UINT m, WPARAM w, LPARAM l)
    {
        if (m == WM_NCCREATE) SetWindowLongPtrW(h, GWLP_USERDATA, (LONG_PTR)((CREATESTRUCTW*)l)->lpCreateParams);
        auto* d = (Impl*)GetWindowLongPtrW(h, GWLP_USERDATA);
        if (d) switch (m)
        {
        case WM_SHOW_LOCK: d->Show(); return 0;
        case WM_HIDE_LOCK: d->Hide(); return 0;
        case WM_LOCAL_KEY: d->OnLocalKey((int)w); return 0;
        case WM_TIMER: d->OnTick(); return 0;
        case WM_CALL: (*(std::function<void()>*)l)(); return 0;
        }
        return DefWindowProcW(h, m, w, l);
    }

    void Show()
    {
        if (active && shown) return;
        active = true;
        typed.clear();
        wrong = false;
        if (GetEnvironmentVariableW(L"APART_TEST_NO_LOCK", nullptr, 0)) { shown = true; Log(L"screen lock on (test)"); return; }
        try
        {
            wallpaper = LoadWallpaper();
            BuildWindows();
            if (blockInput && !blocker) blocker = std::make_unique<InputBlocker>(sync);
            cursor = std::make_unique<CursorHider>();
            shown = true;
            SetTimer(sync, kTimer, 500, nullptr);
            Log(L"screen lock on, monitors: %d", (int)windows.size());
        }
        catch (const LockError& e)
        {
            Fail([code = e.code](int l) { return T((Lang)l, S::LockNoExclude, { std::to_wstring(code) }); });
        }
        catch (const std::exception& e)
        {
            Log(L"screen lock: %s", Wide(e.what()).c_str());
            Fail([](int l) { return T((Lang)l, S::LockFailedGeneric); });
        }
    }

    void Fail(std::function<std::wstring(int)> why)
    {
        Log(L"screen lock failed: %s", why((int)Lang::En).c_str());
        Hide();
        wanted = false;
        if (owner->onFailed) owner->onFailed(why);
    }

    void Hide()
    {
        bool was = active || !windows.empty();
        active = shown = false;
        if (sync) KillTimer(sync, kTimer);
        blocker.reset();
        cursor.reset();
        CloseWindows();
        wallpaper.reset();
        typed.clear();
        wrong = false;
        if (was) Log(L"screen lock off");
    }

    void BuildWindows()
    {
        CloseWindows();
        monitors = EnumerateMonitors();
        for (auto& m : monitors)
        {
            auto w = std::make_unique<Window>();
            w->mon = m;
            w->hwnd = CreateWindowExW(WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_LAYERED | WS_EX_TRANSPARENT,
                                      kLockClass, L"A/Part", WS_POPUP, m.x, m.y, m.width, m.height, nullptr, nullptr, GetModuleHandleW(nullptr), nullptr);
            if (!w->hwnd) throw Error(L"CreateWindowEx: " + WinError(GetLastError()));
            SetLayeredWindowAttributes(w->hwnd, 0, 254, LWA_ALPHA);
            if (!SetWindowDisplayAffinity(w->hwnd, WDA_EXCLUDEFROMCAPTURE))
            {
                DWORD err = GetLastError();
                DestroyWindow(w->hwnd);
                throw LockError(err);
            }
            auto bg = MakeBackground(wallpaper.get(), m.width, m.height);
            HDC screen = GetDC(nullptr);
            w->dc = CreateCompatibleDC(screen);
            ReleaseDC(nullptr, screen);
            bg->GetHBITMAP(Color(0, 0, 0), &w->bmp);
            w->old = SelectObject(w->dc, w->bmp);
            SetWindowLongPtrW(w->hwnd, GWLP_USERDATA, (LONG_PTR)this);
            HWND h = w->hwnd;
            windows.push_back(std::move(w));
            SetWindowPos(h, HWND_TOPMOST, m.x, m.y, m.width, m.height, SWP_NOACTIVATE | SWP_SHOWWINDOW);
            UpdateWindow(h);
        }
        shownMinute = -1;
    }

    void CloseWindows()
    {
        for (auto& w : windows)
        {
            DestroyWindow(w->hwnd);
            if (w->dc) { SelectObject(w->dc, w->old); DeleteDC(w->dc); }
            if (w->bmp) DeleteObject(w->bmp);
        }
        windows.clear();
    }

    void OnTick()
    {
        if (!active) return;
        if (ticks % 4 == 0 && cursor) cursor->Again();
        if (++ticks % 4 == 0 && EnumerateMonitors() != monitors)
        {
            try { BuildWindows(); }
            catch (const std::exception& e) { Log(L"screen lock rebuild: %s", Wide(e.what()).c_str()); }
        }
        for (auto& w : windows)
            SetWindowPos(w->hwnd, HWND_TOPMOST, 0, 0, 0, 0, SWP_NOACTIVATE | SWP_NOMOVE | SWP_NOSIZE | SWP_NOOWNERZORDER);
        SYSTEMTIME t;
        GetLocalTime(&t);
        if (t.wMinute != shownMinute || GetTickCount64() < cooldownUntil + 1000)
        {
            shownMinute = t.wMinute;
            Repaint();
        }
    }

    void Repaint() { for (auto& w : windows) if (w->mon.index == 0) InvalidateRect(w->hwnd, nullptr, FALSE); }

    void OnLocalKey(int vk)
    {
        if (!active) return;
        if (Cooldown()) { Repaint(); return; }
        char c = 0;
        if ((vk >= '0' && vk <= '9') || (vk >= 'A' && vk <= 'Z')) c = (char)vk;
        else if (vk >= VK_NUMPAD0 && vk <= VK_NUMPAD9) c = (char)('0' + vk - VK_NUMPAD0);
        if (c)
        {
            wrong = false;
            if (typed.size() < 40) typed += c;
            if (typed.size() == Config::Normalize(code()).size()) TryCode();
        }
        else if (vk == VK_BACK) { if (!typed.empty()) typed.pop_back(); wrong = false; }
        else if (vk == VK_ESCAPE) { typed.clear(); wrong = false; }
        else if (vk == VK_RETURN) TryCode();
        Repaint();
    }

    void TryCode()
    {
        if (typed.empty()) return;
        std::string want = Config::Normalize(code()), got;
        got.swap(typed);
        if (want.size() >= Config::kMinCode && crypto::FixedTimeEquals(want, got))
        {
            fails = 0;
            Log(L"screen lock: released with the code on this computer");
            Hide();
            wanted = false;
            if (owner->onUnlocked) owner->onUnlocked();
            return;
        }
        fails++;
        Log(L"screen lock: wrong code on this computer (%d)", fails);
        wrong = fails % kFailsBeforeCooldown != 0;
        if (!wrong) cooldownUntil = GetTickCount64() + 30'000ull * (fails / kFailsBeforeCooldown);
    }

    static void PaintLock(Graphics& g, float cx, float y, float u)
    {
        SolidBrush fill(Color(255, 255, 255));
        GraphicsPath body, shackle;
        RoundRect(body, RectF(cx - 13 * u, y + 16 * u, 26 * u, 20 * u), 4 * u);
        g.FillPath(&fill, &body);
        shackle.AddLine(cx - 8 * u, y + 18 * u, cx - 8 * u, y + 10 * u);
        shackle.AddArc(cx - 8 * u, y + 2 * u, 16 * u, 16 * u, 180, 180);
        shackle.AddLine(cx + 8 * u, y + 10 * u, cx + 8 * u, y + 18 * u);
        Pen pen(Color(255, 255, 255), 4 * u);
        g.DrawPath(&pen, &shackle);
    }

    void PaintPanel(Graphics& g, int w, int h)
    {
        g.SetSmoothingMode(SmoothingModeAntiAlias);
        g.SetPixelOffsetMode(PixelOffsetModeHighQuality);
        g.SetTextRenderingHint(TextRenderingHintAntiAlias);
        const float u = std::max(h / 1080.f, 0.75f), cx = w / 2.f;
        StringFormat center(StringFormat::GenericTypographic());
        center.SetAlignment(StringAlignmentCenter);
        center.SetLineAlignment(StringAlignmentCenter);
        center.SetFormatFlags(StringFormatFlagsNoWrap | StringFormatFlagsNoClip);
        auto text = [&](const std::wstring& s, const std::wstring& font, float size, INT style, Color c, RectF r) {
            FontFamily fam(font.c_str());
            Font ft(&fam, size * u, style, UnitPixel);
            SolidBrush b(c);
            g.DrawString(s.c_str(), -1, &ft, r, &center, &b);
        };
        auto line = [&](float y, float height) { return RectF(0, y, (float)w, height * u); };
        const Color white(255, 255, 255);

        SYSTEMTIME now;
        GetLocalTime(&now);
        const wchar_t* locale = Info(UiLang()).locale;
        wchar_t date[128] = {}, time[64] = {};
        GetDateFormatEx(locale, 0, &now, T(S::LockDateFormat).c_str(), date, ARRAYSIZE(date), nullptr);
        CharUpperBuffW(date, 1);
        GetTimeFormatEx(locale, TIME_NOSECONDS, &now, nullptr, time, ARRAYSIZE(time));
        float y = std::max(40 * u, h * 0.09f);
        text(date, fonts->semibold, 24, FontStyleRegular, Color(230, 255, 255, 255), line(y, 29));
        text(time, fonts->regular, 96, FontStyleBold, white, line(y + 25 * u, 115));

        const bool cooldown = Cooldown();
        y = h - std::max(40 * u, h * 0.12f) - 194 * u;
        PaintLock(g, cx, y, u);
        text(T(S::LockTitle), fonts->semibold, 24, FontStyleRegular, white, line(y + 50 * u, 29));
        text(T(S::LockSubtitle), fonts->regular, 14, FontStyleRegular, Color(217, 255, 255, 255), line(y + 89 * u, 17));

        const RectF field(cx - 140 * u, y + 128 * u, 280 * u, 40 * u);
        GraphicsPath capsule;
        RoundRect(capsule, field, 20 * u);
        SolidBrush glass(Color(140, 72, 72, 80));
        g.FillPath(&glass, &capsule);
        if (typed.empty()) text(T(cooldown ? S::LockUnavailable : S::LockPlaceholder), fonts->regular, 14, FontStyleRegular, Color(166, 255, 255, 255), field);
        else
        {
            std::wstring shownCode;
            for (size_t i = 0; i < typed.size(); i++) { if (i && i % 5 == 0) shownCode += L'-'; shownCode += (wchar_t)typed[i]; }
            text(shownCode, fonts->mono, typed.size() > 20 ? 9.f : typed.size() > 12 ? 13.f : 18.f, FontStyleBold, white, field);
        }

        std::wstring hint = T(S::LockHint);
        if (cooldown) hint = T(S::LockTooMany, { std::to_wstring((cooldownUntil - GetTickCount64() + 999) / 1000) });
        else if (wrong) hint = T(S::LockWrong);
        text(hint, fonts->regular, 13, FontStyleRegular, cooldown || wrong ? Color(255, 179, 179) : Color(191, 255, 255, 255), line(y + 178 * u, 16));
    }

    static LRESULT CALLBACK LockProc(HWND h, UINT m, WPARAM w, LPARAM l)
    {
        switch (m)
        {
        case WM_DPICHANGED: return 0;
        case WM_MOUSEACTIVATE: return MA_NOACTIVATE;
        case WM_ERASEBKGND: return 1;
        case WM_PAINT:
        {
            PAINTSTRUCT ps;
            HDC dc = BeginPaint(h, &ps);
            if (auto* d = (Impl*)GetWindowLongPtrW(h, GWLP_USERDATA))
                for (auto& win : d->windows) if (win->hwnd == h)
                {
                    int cw = win->mon.width, ch = win->mon.height;
                    if (win->mon.index != 0) { BitBlt(dc, 0, 0, cw, ch, win->dc, 0, 0, SRCCOPY); break; }
                    HDC mem = CreateCompatibleDC(dc);
                    HBITMAP b = CreateCompatibleBitmap(dc, cw, ch);
                    HGDIOBJ old = SelectObject(mem, b);
                    BitBlt(mem, 0, 0, cw, ch, win->dc, 0, 0, SRCCOPY);
                    { Graphics g(mem); d->PaintPanel(g, cw, ch); }
                    BitBlt(dc, 0, 0, cw, ch, mem, 0, 0, SRCCOPY);
                    SelectObject(mem, old);
                    DeleteObject(b);
                    DeleteDC(mem);
                    break;
                }
            EndPaint(h, &ps);
            return 0;
        }
        }
        return DefWindowProcW(h, m, w, l);
    }

    void Call(std::function<void()> f) { SendMessageW(sync, WM_CALL, 0, (LPARAM)&f); }
};

ScreenLock::ScreenLock(std::function<std::string()> code) : d_(new Impl())
{
    d_->owner = this;
    d_->code = std::move(code);
}

ScreenLock::~ScreenLock()
{
    if (!d_->thread.joinable()) return;
    PostThreadMessageW(GetThreadId(d_->thread.native_handle()), WM_QUIT, 0, 0);
    d_->thread.join();
}

bool ScreenLock::Active() const { return d_->wanted; }
bool ScreenLock::Shown() const { return d_->shown; }

void ScreenLock::Set(bool on)
{
    std::lock_guard g(d_->gate);
    d_->wanted = on;
    if (!d_->sync)
    {
        if (!on) return;
        d_->Start();
    }
    PostMessageW(d_->sync, on ? WM_SHOW_LOCK : WM_HIDE_LOCK, 0, 0);
}

int ScreenLock::SelfTest(const std::wstring& outFile)
{
    std::wstring result;
    int rc = 3;
    try
    {
        EnsureGdiplus();
        MonitorInfo mon = EnumerateMonitors()[0];
        ScreenCapturer cap;
        cap.Configure(mon, 0);
        auto grab = [&] {
            bool changed;
            cap.ForceFull();
            if (!cap.Grab(changed)) throw Error(L"screen capture failed");
            return std::vector<uint32_t>(cap.Bits(), cap.Bits() + (size_t)cap.Width() * cap.Height());
        };
        auto before = grab();
        ScreenLock sl([] { return std::string("ABCDEFGHJK"); });
        sl.d_->blockInput = false;
        std::wstring failed;
        sl.onFailed = [&](std::function<std::wstring(int)> why) { failed = why((int)Lang::En); };
        sl.Set(true);
        Sleep(1500);
        size_t windows = 0;
        sl.d_->Call([&] {
            windows = sl.d_->windows.size();
            if (outFile.empty()) return;
            sl.d_->typed = "ABCDEFG";
            auto bmp = MakeBackground(sl.d_->wallpaper.get(), mon.width, mon.height);
            { Graphics g(bmp.get()); sl.d_->PaintPanel(g, mon.width, mon.height); }
            Bitmap half(mon.width / 2, mon.height / 2, PixelFormat32bppARGB);
            { Graphics g(&half); g.SetInterpolationMode(InterpolationModeHighQualityBicubic); g.DrawImage(bmp.get(), 0, 0, mon.width / 2, mon.height / 2); }
            CLSID png;
            if (EncoderClsid(L"image/png", png)) half.Save((outFile + L".preview.png").c_str(), &png);
        });
        auto during = grab();
        sl.Set(false);
        Sleep(300);
        double sum = 0;
        for (size_t i = 0; i < before.size(); i++)
            for (int s = 0; s < 24; s += 8) sum += std::abs((int)(before[i] >> s & 255) - (int)(during[i] >> s & 255));
        double diff = sum / (before.size() * 3.0);
        rc = !failed.empty() || windows == 0 ? 3 : diff < 6 ? 0 : 2;
        wchar_t buf[128];
        swprintf_s(buf, L"windows=%d meanDiff=%.2f failed=", (int)windows, diff);
        result = buf + (failed.empty() ? L"-" : failed);
    }
    catch (const std::exception& e) { result = L"error: " + Wide(e.what()); }
    std::string u = Utf8(result);
    if (!outFile.empty()) WriteFileBytes(outFile, u.data(), u.size());
    return rc;
}
