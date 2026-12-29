#pragma once
#include "common.h"

inline constexpr const char* kCodecs[] = { "h264", "hevc", "av1" };
int CodecIndex(const std::string& name);

class VideoEncoder
{
public:
    std::string codec;
    int index = 0;
    std::wstring name;

    static const std::vector<std::string>& Available();
    static std::unique_ptr<VideoEncoder> Create(const std::string& codec, int w, int h, int fps, int kbps, std::wstring& error);
    ~VideoEncoder();

    bool Encode(const uint32_t* bgra, int stride, bool forceKey, const std::function<void(const uint8_t*, size_t, bool)>& unit);

private:
    VideoEncoder() = default;
    void* handle_ = nullptr;
    Bytes out_;
};
