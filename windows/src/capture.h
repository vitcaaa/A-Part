#pragma once
#include "common.h"

struct MonitorInfo
{
    int index = 0, x = 0, y = 0, width = 1, height = 1;
    bool primary = true;
    std::wstring name;
    bool operator==(const MonitorInfo&) const = default;
};

std::vector<MonitorInfo> EnumerateMonitors();

namespace desktop
{
    bool Ensure();
    std::wstring Current();
}

struct CursorState
{
    int x = -1, y = -1;
    uint8_t shape = 255;
    bool visible = false;
    bool operator==(const CursorState&) const = default;
};

class ScreenCapturer
{
public:
    ~ScreenCapturer() { Release(); }

    void Configure(const MonitorInfo& mon, int maxWidth);
    void ForceFull() { forceFull_ = true; }
    void Reset();

    bool Grab(bool& changed);
    Bytes Capture(uint32_t frameId, int quality);

    CursorState Cursor() const;
    const uint32_t* Bits() const { return bits_; }
    int Width() const { return w_; }
    int Height() const { return h_; }
    const MonitorInfo& Monitor() const { return mon_; }

private:
    bool Blt();
    std::vector<RECT> FindDirty() const;
    Bytes EncodeJpeg(const RECT& r, int quality) const;
    void Release();

    HDC dc_ = nullptr;
    HBITMAP dib_ = nullptr;
    HGDIOBJ old_ = nullptr;
    uint32_t* bits_ = nullptr;
    std::vector<uint32_t> prev_;
    int w_ = 0, h_ = 0;
    bool forceFull_ = true;
    MonitorInfo mon_;
};
