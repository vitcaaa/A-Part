#pragma once
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <objbase.h>

#include <algorithm>
#include <atomic>
#include <cstdint>
#include <functional>
#include <initializer_list>
#include <memory>
#include <mutex>
#include <stdexcept>
#include <string>
#include <string_view>
#include <thread>
#include <vector>

inline constexpr wchar_t kVersion[] = L"rev.1";
inline constexpr char kVersionA[] = "rev.1";
inline constexpr wchar_t kServiceName[] = L"APart";
inline constexpr wchar_t kPipeName[] = L"\\\\.\\pipe\\APart.Agent";
inline constexpr wchar_t kFilePipeName[] = L"\\\\.\\pipe\\APart.Files";
inline constexpr int kDefaultPort = 31313, kMaxPort = 65535;

using Bytes = std::vector<uint8_t>;

inline constexpr ULONG_PTR kInputTag = 0x41505254;

std::string Utf8(std::wstring_view s);
std::wstring Wide(std::string_view s);
std::wstring Lower(std::wstring s);
std::wstring Trim(std::wstring s);
bool IEquals(std::wstring_view a, std::wstring_view b);

std::wstring WinError(DWORD code);

void Log(const wchar_t* fmt, ...);

struct Error : std::runtime_error
{
    std::wstring text;
    explicit Error(std::wstring t) : std::runtime_error(Utf8(t)), text(std::move(t)) {}
};

class Handle
{
    HANDLE h_ = nullptr;
public:
    Handle() = default;
    explicit Handle(HANDLE h) : h_(h == INVALID_HANDLE_VALUE ? nullptr : h) {}
    Handle(Handle&& o) noexcept : h_(o.release()) {}
    Handle& operator=(Handle&& o) noexcept { if (this != &o) { reset(); h_ = o.release(); } return *this; }
    Handle(const Handle&) = delete;
    Handle& operator=(const Handle&) = delete;
    ~Handle() { reset(); }
    void reset(HANDLE h = nullptr) { if (h_) CloseHandle(h_); h_ = h == INVALID_HANDLE_VALUE ? nullptr : h; }
    HANDLE release() { HANDLE h = h_; h_ = nullptr; return h; }
    HANDLE get() const { return h_; }
    HANDLE* put() { reset(); return &h_; }
    explicit operator bool() const { return h_ != nullptr; }
};

namespace paths
{
    std::wstring Exe();
    std::wstring InstallDir();
    std::wstring InstalledExe();
    std::wstring DataDir();
    std::wstring ConfigFile();
    std::wstring LogFile();
    std::wstring System32(const wchar_t* file);
    std::wstring FileName(const std::wstring& path);
    std::wstring DirName(const std::wstring& path);
    bool Exists(const std::wstring& path);
}

struct ProcessResult { int code = -1; std::string output; };

ProcessResult RunProcess(std::wstring commandLine, DWORD timeoutMs = 60'000);
bool StartDetached(std::wstring commandLine);
std::wstring RunPowerShell(const std::wstring& script, DWORD timeoutMs = 120'000);

bool ReadFileBytes(const std::wstring& path, Bytes& out);
bool WriteFileBytes(const std::wstring& path, const void* data, size_t size);

std::string_view Resource(int id);

std::wstring RegString(HKEY root, const std::wstring& key, const wchar_t* name);
DWORD RegDword(HKEY root, const std::wstring& key, const wchar_t* name, DWORD def);
bool RegSet(HKEY root, const std::wstring& key, const wchar_t* name, const std::wstring& value);
bool RegSet(HKEY root, const std::wstring& key, const wchar_t* name, DWORD value);

std::wstring HostName();

bool SetClipboard(const std::wstring& text);
