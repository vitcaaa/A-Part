#include "pipe_io.h"
#include <sddl.h>

namespace pipeio
{
    std::wstring TestName(const wchar_t* name)
    {
        wchar_t suffix[64] = {};
        GetEnvironmentVariableW(L"APART_TEST_SUFFIX", suffix, ARRAYSIZE(suffix));
        return std::wstring(name) + suffix;
    }

    HANDLE CreateServer(const wchar_t* name, DWORD maxInstances)
    {
        SECURITY_ATTRIBUTES sa = { sizeof(sa) };
        if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(L"D:(A;;GA;;;SY)(A;;GA;;;BA)(A;;0x12019b;;;IU)", SDDL_REVISION_1,
                                                                  &sa.lpSecurityDescriptor, nullptr)) return nullptr;
        HANDLE h = CreateNamedPipeW(TestName(name).c_str(), PIPE_ACCESS_DUPLEX, PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_WAIT | PIPE_REJECT_REMOTE_CLIENTS,
                                    maxInstances, 1 << 16, 1 << 16, 0, &sa);
        DWORD err = GetLastError();
        LocalFree(sa.lpSecurityDescriptor);
        SetLastError(err);
        return h == INVALID_HANDLE_VALUE ? nullptr : h;
    }

    HANDLE Connect(const wchar_t* name, DWORD timeoutMs, DWORD flags)
    {
        ULONGLONG end = GetTickCount64() + timeoutMs;
        const std::wstring full = TestName(name);
        for (;;)
        {
            HANDLE h = CreateFileW(full.c_str(), GENERIC_READ | GENERIC_WRITE, 0, nullptr, OPEN_EXISTING, SECURITY_SQOS_PRESENT | SECURITY_IDENTIFICATION | flags, nullptr);
            if (h != INVALID_HANDLE_VALUE) return h;
            if (GetTickCount64() >= end) return nullptr;
            if (GetLastError() == ERROR_PIPE_BUSY) WaitNamedPipeW(full.c_str(), 200); else Sleep(50);
        }
    }

    bool ReadExact(HANDLE h, void* p, size_t n)
    {
        auto* c = (uint8_t*)p;
        while (n > 0)
        {
            DWORD r = 0;
            if (!ReadFile(h, c, (DWORD)std::min<size_t>(n, 1 << 20), &r, nullptr) || r == 0) return false;
            c += r;
            n -= r;
        }
        return true;
    }

    bool WriteAll(HANDLE h, const void* p, size_t n)
    {
        auto* c = (const uint8_t*)p;
        while (n > 0)
        {
            DWORD w = 0;
            if (!WriteFile(h, c, (DWORD)std::min<size_t>(n, 1 << 20), &w, nullptr) || w == 0) return false;
            c += w;
            n -= w;
        }
        return true;
    }

    bool WriteBlob(HANDLE h, std::string_view data)
    {
        uint32_t len = (uint32_t)data.size();
        std::string b((const char*)&len, 4);
        b += data;
        return WriteAll(h, b.data(), b.size());
    }

    bool ReadBlob(HANDLE h, std::string& data, size_t max)
    {
        uint32_t len = 0;
        if (!ReadExact(h, &len, 4) || len > max) return false;
        data.resize(len);
        return ReadExact(h, data.data(), len);
    }

    bool WriteStatus(HANDLE h, uint8_t status, const std::wstring& text)
    {
        std::string t = Utf8(text), b(1, (char)status);
        uint32_t len = (uint32_t)t.size();
        b.append((const char*)&len, 4);
        b += t;
        return WriteAll(h, b.data(), b.size());
    }

    bool ReadStatus(HANDLE h, uint8_t& status, std::wstring& text)
    {
        std::string t;
        if (!ReadExact(h, &status, 1) || !ReadBlob(h, t, 64 * 1024)) return false;
        text = Wide(t);
        return true;
    }

    std::string Query(const std::string& command)
    {
        Handle h(Connect(kPipeName, 800));
        std::string line = command + "\n", out;
        if (!h || !WriteAll(h.get(), line.data(), line.size())) return {};
        char buf[4096];
        DWORD n = 0;
        while (out.find('\n') == std::string::npos && out.size() < (1 << 20) && ReadFile(h.get(), buf, sizeof(buf), &n, nullptr) && n > 0)
            out.append(buf, n);
        size_t end = out.find_first_of("\r\n");
        return end == std::string::npos ? std::string() : out.substr(0, end);
    }
}
