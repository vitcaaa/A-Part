#include "input.h"
#include <cmath>

InputInjector::InputInjector() { std::thread([this] { Loop(); }).detach(); }

void InputInjector::Post(std::function<void()> a)
{
    {
        std::lock_guard g(lock_);
        if (queue_.size() >= 4096) return;
        queue_.push_back(std::move(a));
    }
    cv_.notify_one();
}

void InputInjector::Loop()
{
    for (;;)
    {
        std::function<void()> a;
        {
            std::unique_lock g(lock_);
            cv_.wait(g, [this] { return !queue_.empty(); });
            a = std::move(queue_.front());
            queue_.pop_front();
        }
        desktop::Ensure();
        a();
    }
}

static INPUT MouseInput(DWORD flags, DWORD data = 0)
{
    INPUT i = { INPUT_MOUSE };
    i.mi.dwFlags = flags;
    i.mi.mouseData = data;
    i.mi.dwExtraInfo = kInputTag;
    return i;
}

void InputInjector::MoveTo(double sx, double sy)
{
    int vx = GetSystemMetrics(SM_XVIRTUALSCREEN), vy = GetSystemMetrics(SM_YVIRTUALSCREEN);
    int vw = std::max(2, GetSystemMetrics(SM_CXVIRTUALSCREEN)), vh = std::max(2, GetSystemMetrics(SM_CYVIRTUALSCREEN));
    INPUT i = MouseInput(MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK);
    i.mi.dx = (LONG)std::lround((sx - vx) * 65535.0 / (vw - 1));
    i.mi.dy = (LONG)std::lround((sy - vy) * 65535.0 / (vh - 1));
    SendInput(1, &i, sizeof(i));
}

void InputInjector::MoveBy(double dx, double dy, const MonitorInfo& m)
{
    POINT p;
    if (!GetCursorPos(&p)) return;
    fracX_ += dx; fracY_ += dy;
    int ix = (int)std::trunc(fracX_), iy = (int)std::trunc(fracY_);
    fracX_ -= ix; fracY_ -= iy;
    if (ix == 0 && iy == 0) return;
    MoveTo(std::clamp<double>(p.x + ix, m.x, m.x + m.width - 1), std::clamp<double>(p.y + iy, m.y, m.y + m.height - 1));
}

void InputInjector::Button(int button, bool down)
{
    DWORD f = button == 1 ? (down ? MOUSEEVENTF_RIGHTDOWN : MOUSEEVENTF_RIGHTUP)
            : button == 2 ? (down ? MOUSEEVENTF_MIDDLEDOWN : MOUSEEVENTF_MIDDLEUP)
                          : (down ? MOUSEEVENTF_LEFTDOWN : MOUSEEVENTF_LEFTUP);
    INPUT i = MouseInput(f);
    SendInput(1, &i, sizeof(i));
}

void InputInjector::Wheel(int dy, int dx)
{
    if (dy) { INPUT i = MouseInput(MOUSEEVENTF_WHEEL, (DWORD)dy); SendInput(1, &i, sizeof(i)); }
    if (dx) { INPUT i = MouseInput(MOUSEEVENTF_HWHEEL, (DWORD)dx); SendInput(1, &i, sizeof(i)); }
}

static bool IsExtended(uint16_t vk)
{
    return (vk >= VK_PRIOR && vk <= VK_DOWN) || vk == VK_SNAPSHOT || vk == VK_INSERT || vk == VK_DELETE ||
           vk == VK_LWIN || vk == VK_RWIN || vk == VK_APPS || vk == VK_DIVIDE || vk == VK_NUMLOCK ||
           vk == VK_RCONTROL || vk == VK_RMENU;
}

void InputInjector::Key(uint16_t vk, bool down)
{
    INPUT i = { INPUT_KEYBOARD };
    i.ki.wVk = vk;
    i.ki.wScan = (WORD)MapVirtualKeyW(vk, MAPVK_VK_TO_VSC);
    i.ki.dwFlags = (down ? 0 : KEYEVENTF_KEYUP) | (IsExtended(vk) ? KEYEVENTF_EXTENDEDKEY : 0);
    i.ki.dwExtraInfo = kInputTag;
    SendInput(1, &i, sizeof(i));
}

void InputInjector::TypeText(const std::wstring& text)
{
    for (wchar_t ch : text)
    {
        if (ch == L'\r') continue;
        if (ch == L'\n' || ch == L'\t')
        {
            WORD vk = ch == L'\n' ? VK_RETURN : VK_TAB;
            Key(vk, true);
            Key(vk, false);
            continue;
        }
        INPUT p[2] = {};
        p[0].type = INPUT_KEYBOARD;
        p[0].ki.wScan = ch;
        p[0].ki.dwFlags = KEYEVENTF_UNICODE;
        p[0].ki.dwExtraInfo = kInputTag;
        p[1] = p[0];
        p[1].ki.dwFlags |= KEYEVENTF_KEYUP;
        SendInput(2, p, sizeof(INPUT));
    }
}

void InputInjector::SecureAttention()
{
    using Fn = void(WINAPI*)(BOOL);
    static const Fn sas = [] {
        HMODULE m = LoadLibraryExW(L"sas.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
        return m ? (Fn)GetProcAddress(m, "SendSAS") : nullptr;
    }();
    if (sas) sas(FALSE); else Log(L"SendSAS is not available");
}
