#pragma once
#include <array>
#include <cstdint>

struct DisplayMode
{
    uint32_t width, height, hz;
    bool operator==(const DisplayMode&) const = default;
};

struct ModeList
{
    std::array<DisplayMode, 4> items{};
    uint32_t count = 0;

    void Add(DisplayMode m)
    {
        for (uint32_t i = 0; i < count; i++) if (items[i] == m) return;
        if (count < items.size()) items[count++] = m;
    }
};

inline ModeList MakeModes(uint32_t width, uint32_t height)
{
    ModeList l;
    if (width >= 640 && width <= 7680 && height >= 480 && height <= 4320) l.Add({ width & ~1u, height & ~1u, 60 });
    l.Add({ 1920, 1080, 60 });
    l.Add({ 2560, 1440, 60 });
    l.Add({ 1280, 720, 60 });
    return l;
}

using Edid = std::array<uint8_t, 128>;

inline Edid MakeEdid(DisplayMode m)
{
    if (m.width > 3840 || m.height > 2160) m = { 3840, 2160, 60 };
    Edid e{};
    auto put = [&e](size_t at, std::initializer_list<int> bytes) { for (int b : bytes) e[at++] = (uint8_t)b; };
    put(0, { 0, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0 });
    const int vendor = ('A' - 64) << 10 | ('P' - 64) << 5 | ('T' - 64);
    put(8, { vendor >> 8, vendor & 0xFF, 0x01, 0x00, 1, 0, 0, 0, 0xFF, 2026 - 1990, 1, 4 });
    const uint32_t mmW = m.width * 254 / 960, mmH = m.height * 254 / 960;
    put(20, { 0xA5, (int)((mmW + 5) / 10), (int)((mmH + 5) / 10), 120, 0x06 });
    put(25, { 0xEE, 0x91, 0xA3, 0x54, 0x4C, 0x99, 0x26, 0x0F, 0x50, 0x54 });
    for (size_t i = 38; i < 54; i++) e[i] = 1;

    const uint32_t hBlank = 160;
    uint32_t vBlank = 0;
    while ((uint64_t)vBlank * 1'000'000 < 460ull * m.hz * (m.height + vBlank)) vBlank++;
    const uint32_t clock = (uint32_t)((uint64_t)(m.width + hBlank) * (m.height + vBlank) * m.hz / 10'000);
    const int vSync = 5;
    put(54, { (int)(clock & 0xFF), (int)(clock >> 8),
              (int)(m.width & 0xFF), (int)hBlank, (int)(m.width >> 8 << 4),
              (int)(m.height & 0xFF), (int)(vBlank & 0xFF), (int)(m.height >> 8 << 4 | vBlank >> 8),
              48, 32, 3 << 4 | vSync, 0,
              (int)(mmW & 0xFF), (int)(mmH & 0xFF), (int)(mmW >> 8 << 4 | mmH >> 8), 0, 0, 0x1A });
    put(72, { 0, 0, 0, 0xFC, 0, 'A', '/', 'P', 'a', 'r', 't', '\n', ' ', ' ', ' ', ' ', ' ', ' ' });
    put(90, { 0, 0, 0, 0x10, 0 });
    put(108, { 0, 0, 0, 0x10, 0 });
    uint8_t sum = 0;
    for (size_t i = 0; i < 127; i++) sum = (uint8_t)(sum + e[i]);
    e[127] = (uint8_t)(0 - sum);
    return e;
}
