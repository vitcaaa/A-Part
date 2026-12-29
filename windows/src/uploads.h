#pragma once
#include "i18n.h"
#include "common.h"
#include <map>

class UploadReceiver
{
public:
    using Result = std::function<void(uint32_t id, bool ok, const std::wstring& text)>;
    UploadReceiver(Result result, std::function<void(const std::wstring&)> saved) : result_(std::move(result)), saved_(std::move(saved)) {}
    ~UploadReceiver();

    Lang lang = Lang::Ru;

    void Begin(uint32_t id, int64_t size, const std::string& name);
    void Chunk(uint32_t id, const uint8_t* data, size_t len);
    void End(uint32_t id, bool ok);

private:
    struct Upload { Handle file; std::wstring tmp, final; int64_t size = 0, received = 0; };
    bool Prepare(std::wstring& error);
    void Abort(uint32_t id, const std::wstring& text);
    void Remove(const std::wstring& path);

    std::map<uint32_t, Upload> ups_;
    Result result_;
    std::function<void(const std::wstring&)> saved_;
    Handle token_;
    std::wstring desktop_;
};
