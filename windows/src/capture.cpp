#include "capture.h"
#include "crypto.h"
#include "gdiplus_init.h"
#include <cmath>
#include <map>

#pragma comment(lib, "gdiplus.lib")
#pragma comment(lib, "gdi32.lib")
#pragma comment(lib, "user32.lib")

static constexpr int kTile = 64;

void EnsureGdiplus()
{
    static ULONG_PTR token = [] {
        ULONG_PTR t = 0;
        Gdiplus::GdiplusStartupInput in;
        Gdiplus::GdiplusStartup(&t, &in, nullptr);
        return t;
    }();
    (void)token;
}

bool EncoderClsid(const wchar_t* mime, CLSID& out)
{
    EnsureGdiplus();
    UINT n = 0, size = 0;
    Gdiplus::GetImageEncodersSize(&n, &size);
    Bytes buf(size);
    auto* info = (Gdiplus::ImageCodecInfo*)buf.data();
    if (!size || Gdiplus::GetImageEncoders(n, size, info) != Gdiplus::Ok) return false;
    for (UINT i = 0; i < n; i++)
        if (wcscmp(info[i].MimeType, mime) == 0) { out = info[i].Clsid; return true; }
    return false;
}

std::vector<MonitorInfo> EnumerateMonitors()
{
    std::vector<MonitorInfo> list;
    EnumDisplayMonitors(nullptr, nullptr, [](HMONITOR h, HDC, LPRECT, LPARAM p) -> BOOL {
        MONITORINFOEXW mi = {};
        mi.cbSize = sizeof(mi);
        if (GetMonitorInfoW(h, &mi))
        {
            const RECT& r = mi.rcMonitor;
            ((std::vector<MonitorInfo>*)p)->push_back({ 0, r.left, r.top, r.right - r.left, r.bottom - r.top,
                                                        (mi.dwFlags & MONITORINFOF_PRIMARY) != 0, mi.szDevice });
        }
        return TRUE;
    }, (LPARAM)&list);
    std::stable_sort(list.begin(), list.end(), [](const MonitorInfo& a, const MonitorInfo& b) {
        if (a.primary != b.primary) return a.primary;
        return a.x != b.x ? a.x < b.x : a.y < b.y;
    });
    for (size_t i = 0; i < list.size(); i++) list[i].index = (int)i;
    if (list.empty()) list.push_back({ 0, 0, 0, std::max(1, GetSystemMetrics(SM_CXSCREEN)), std::max(1, GetSystemMetrics(SM_CYSCREEN)), true, L"DISPLAY" });
    return list;
}

namespace desktop
{
    static thread_local std::wstring t_name;
    static thread_local HDESK t_handle;

    std::wstring Current() { return t_name.empty() ? L"Default" : t_name; }

    bool Ensure()
    {
        HDESK d = OpenInputDesktop(0, FALSE, MAXIMUM_ALLOWED);
        if (!d) return false;
        wchar_t name[256] = {};
        DWORD need = 0;
        GetUserObjectInformationW(d, UOI_NAME, name, sizeof(name), &need);
        if (t_name == name || !SetThreadDesktop(d)) { CloseDesktop(d); return false; }
        if (t_handle) CloseDesktop(t_handle);
        t_handle = d;
        bool changed = !t_name.empty();
        t_name = name;
        return changed;
    }
}

void ScreenCapturer::Configure(const MonitorInfo& mon, int maxWidth)
{
    int w = mon.width, h = mon.height;
    if (maxWidth > 0 && w > maxWidth)
    {
        h = (int)std::lround(h * (maxWidth / (double)w));
        w = maxWidth;
    }
    w &= ~1; h &= ~1;
    if (w == w_ && h == h_ && mon == mon_ && dc_) return;
    Release();
    mon_ = mon;
    w_ = w; h_ = h;
    HDC screen = GetDC(nullptr);
    dc_ = CreateCompatibleDC(screen);
    BITMAPINFO bi = {};
    bi.bmiHeader = { sizeof(BITMAPINFOHEADER), w, -h, 1, 32, BI_RGB };
    dib_ = CreateDIBSection(screen, &bi, DIB_RGB_COLORS, (void**)&bits_, nullptr, 0);
    ReleaseDC(nullptr, screen);
    if (!dc_ || !dib_) { Release(); throw Error(L"CreateDIBSection"); }
    old_ = SelectObject(dc_, dib_);
    SetStretchBltMode(dc_, HALFTONE);
    SetBrushOrgEx(dc_, 0, 0, nullptr);
    prev_.assign((size_t)w * h, 0);
    forceFull_ = true;
}

void ScreenCapturer::Reset()
{
    MonitorInfo m = mon_;
    int mw = w_ == m.width ? 0 : w_;
    Release();
    w_ = h_ = 0;
    Configure(m, mw);
}

void ScreenCapturer::Release()
{
    if (dc_) { if (old_) SelectObject(dc_, old_); DeleteDC(dc_); }
    if (dib_) DeleteObject(dib_);
    dc_ = nullptr; dib_ = nullptr; old_ = nullptr; bits_ = nullptr;
}

bool ScreenCapturer::Blt()
{
    if (!dc_) return false;
    HDC screen = GetDC(nullptr);
    if (!screen) return false;
    BOOL ok = w_ == mon_.width && h_ == mon_.height
        ? BitBlt(dc_, 0, 0, w_, h_, screen, mon_.x, mon_.y, SRCCOPY)
        : StretchBlt(dc_, 0, 0, w_, h_, screen, mon_.x, mon_.y, mon_.width, mon_.height, SRCCOPY);
    ReleaseDC(nullptr, screen);
    GdiFlush();
    return ok;
}

bool ScreenCapturer::Grab(bool& changed)
{
    changed = false;
    if (!Blt()) return false;
    size_t bytes = prev_.size() * 4;
    changed = forceFull_ || memcmp(bits_, prev_.data(), bytes) != 0;
    forceFull_ = false;
    if (changed) memcpy(prev_.data(), bits_, bytes);
    return true;
}

Bytes ScreenCapturer::Capture(uint32_t frameId, int quality)
{
    if (!Blt()) return {};
    std::vector<RECT> rects;
    if (forceFull_) rects.push_back({ 0, 0, w_, h_ }); else rects = FindDirty();
    if (rects.empty()) return {};
    forceFull_ = false;
    memcpy(prev_.data(), bits_, prev_.size() * 4);

    std::vector<Bytes> jpegs(rects.size());
    std::atomic<size_t> next{ 0 };
    auto work = [&] { for (size_t i; (i = next++) < rects.size();) jpegs[i] = EncodeJpeg(rects[i], quality); };
    std::vector<std::thread> pool;
    for (size_t i = 1; i < std::min<size_t>(4, rects.size()); i++) pool.emplace_back(work);
    work();
    for (auto& t : pool) t.join();

    size_t size = 11 + rects.size() * 12;
    for (auto& j : jpegs) size += j.size();
    Writer m(msg::Frame, size);
    m.U32(frameId).U16((uint16_t)w_).U16((uint16_t)h_).U16((uint16_t)rects.size());
    for (size_t i = 0; i < rects.size(); i++)
    {
        const RECT& r = rects[i];
        m.U16((uint16_t)r.left).U16((uint16_t)r.top).U16((uint16_t)(r.right - r.left)).U16((uint16_t)(r.bottom - r.top));
        m.U32((uint32_t)jpegs[i].size()).Raw(jpegs[i].data(), jpegs[i].size());
    }
    return std::move(m.b);
}

std::vector<RECT> ScreenCapturer::FindDirty() const
{
    int cols = (w_ + kTile - 1) / kTile, rows = (h_ + kTile - 1) / kTile, count = 0;
    std::vector<char> dirty((size_t)cols * rows);
    for (int ty = 0; ty < rows; ty++)
        for (int tx = 0; tx < cols; tx++)
        {
            int x0 = tx * kTile, tw = std::min(kTile, w_ - x0);
            for (int y = ty * kTile, y1 = std::min(y + kTile, h_); y < y1; y++)
            {
                size_t o = (size_t)y * w_ + x0;
                if (memcmp(bits_ + o, prev_.data() + o, tw * 4) != 0) { dirty[ty * cols + tx] = 1; count++; break; }
            }
        }
    std::vector<RECT> result;
    if (count == 0) return result;
    if (count > rows * cols * 55 / 100) { result.push_back({ 0, 0, w_, h_ }); return result; }

    std::map<std::pair<int, int>, RECT> open;
    for (int ty = 0; ty < rows; ty++)
    {
        std::map<std::pair<int, int>, RECT> next;
        for (int tx = 0; tx < cols; tx++)
        {
            if (!dirty[ty * cols + tx]) continue;
            int start = tx;
            while (tx + 1 < cols && dirty[ty * cols + tx + 1]) tx++;
            LONG y0 = ty * kTile, y1 = std::min(y0 + kTile, (LONG)h_);
            std::pair<int, int> key(start, tx);
            auto above = open.find(key);
            if (above != open.end()) { above->second.bottom = y1; next[key] = above->second; open.erase(above); }
            else next[key] = { start * kTile, y0, std::min((tx + 1) * kTile, w_), y1 };
        }
        for (auto& o : open) result.push_back(o.second);
        open = std::move(next);
    }
    for (auto& o : open) result.push_back(o.second);
    return result;
}

Bytes ScreenCapturer::EncodeJpeg(const RECT& r, int quality) const
{
    static CLSID clsid;
    static const bool ok = EncoderClsid(L"image/jpeg", clsid);
    Bytes out;
    if (!ok) return out;
    Gdiplus::Bitmap bmp(r.right - r.left, r.bottom - r.top, w_ * 4, PixelFormat32bppRGB, (BYTE*)(bits_ + (size_t)r.top * w_ + r.left));
    IStream* stream = nullptr;
    if (FAILED(CreateStreamOnHGlobal(nullptr, TRUE, &stream))) return out;
    Gdiplus::EncoderParameters ep;
    ULONG q = quality;
    ep.Count = 1;
    ep.Parameter[0] = { Gdiplus::EncoderQuality, 1, Gdiplus::EncoderParameterValueTypeLong, &q };
    if (bmp.Save(stream, &clsid, &ep) == Gdiplus::Ok)
    {
        STATSTG st = {};
        stream->Stat(&st, STATFLAG_NONAME);
        out.resize(st.cbSize.LowPart);
        stream->Seek({}, STREAM_SEEK_SET, nullptr);
        ULONG got = 0;
        stream->Read(out.data(), (ULONG)out.size(), &got);
        out.resize(got);
    }
    stream->Release();
    return out;
}

CursorState ScreenCapturer::Cursor() const
{
    static const std::map<HCURSOR, uint8_t> shapes = [] {
        std::map<HCURSOR, uint8_t> m;
        const std::pair<LPCWSTR, uint8_t> ids[] = {
            { IDC_ARROW, 0 }, { IDC_IBEAM, 1 }, { IDC_HAND, 2 }, { IDC_WAIT, 3 }, { IDC_CROSS, 4 }, { IDC_SIZEWE, 5 },
            { IDC_SIZENS, 6 }, { IDC_SIZENWSE, 7 }, { IDC_SIZENESW, 8 }, { IDC_SIZEALL, 9 }, { IDC_NO, 10 }, { IDC_APPSTARTING, 11 } };
        for (auto& [id, shape] : ids) if (HCURSOR c = LoadCursorW(nullptr, id)) m.emplace(c, shape);
        return m;
    }();
    CURSORINFO ci = { sizeof(ci) };
    if (!GetCursorInfo(&ci)) return { 0, 0, 0, false };
    const MonitorInfo& m = mon_;
    bool visible = (ci.flags & CURSOR_SHOWING) != 0 && ci.ptScreenPos.x >= m.x && ci.ptScreenPos.x < m.x + m.width &&
                   ci.ptScreenPos.y >= m.y && ci.ptScreenPos.y < m.y + m.height;
    int x = (int)((ci.ptScreenPos.x - m.x) * (w_ / (double)m.width));
    int y = (int)((ci.ptScreenPos.y - m.y) * (h_ / (double)m.height));
    auto s = shapes.find(ci.hCursor);
    return { std::clamp(x, 0, std::max(0, w_ - 1)), std::clamp(y, 0, std::max(0, h_ - 1)), s == shapes.end() ? (uint8_t)0 : s->second, visible };
}
