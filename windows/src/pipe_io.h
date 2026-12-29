#pragma once
#include "common.h"

namespace pipeio
{
    std::wstring TestName(const wchar_t* name);

    HANDLE CreateServer(const wchar_t* name, DWORD maxInstances);
    HANDLE Connect(const wchar_t* name, DWORD timeoutMs, DWORD flags = 0);

    bool ReadExact(HANDLE h, void* p, size_t n);
    bool WriteAll(HANDLE h, const void* p, size_t n);

    bool WriteBlob(HANDLE h, std::string_view data);
    bool ReadBlob(HANDLE h, std::string& data, size_t max);
    bool WriteStatus(HANDLE h, uint8_t status, const std::wstring& text);
    bool ReadStatus(HANDLE h, uint8_t& status, std::wstring& text);

    std::string Query(const std::string& command);
}
