#include "common.h"
#include <shlobj.h>
#include <cstdarg>

std::string Utf8(std::wstring_view s)
{
    if (s.empty()) return {};
    int n = WideCharToMultiByte(CP_UTF8, 0, s.data(), (int)s.size(), nullptr, 0, nullptr, nullptr);
    std::string r(n, '\0');
    WideCharToMultiByte(CP_UTF8, 0, s.data(), (int)s.size(), r.data(), n, nullptr, nullptr);
    return r;
}

std::wstring Wide(std::string_view s)
{
    if (s.empty()) return {};
    int n = MultiByteToWideChar(CP_UTF8, 0, s.data(), (int)s.size(), nullptr, 0);
    std::wstring r(n, L'\0');
    MultiByteToWideChar(CP_UTF8, 0, s.data(), (int)s.size(), r.data(), n);
    return r;
}

std::wstring Lower(std::wstring s)
{
    if (!s.empty()) CharLowerBuffW(s.data(), (DWORD)s.size());
    return s;
}

std::wstring Trim(std::wstring s)
{
    auto ws = [](wchar_t c) { return c == L' ' || c == L'\t' || c == L'\r' || c == L'\n' || c == L'\0'; };
    while (!s.empty() && ws(s.back())) s.pop_back();
    size_t i = 0;
    while (i < s.size() && ws(s[i])) i++;
    return s.substr(i);
}

bool IEquals(std::wstring_view a, std::wstring_view b)
{
    return CompareStringOrdinal(a.data(), (int)a.size(), b.data(), (int)b.size(), TRUE) == CSTR_EQUAL;
}

std::wstring WinError(DWORD code)
{
    wchar_t* buf = nullptr;
    DWORD n = FormatMessageW(FORMAT_MESSAGE_ALLOCATE_BUFFER | FORMAT_MESSAGE_FROM_SYSTEM | FORMAT_MESSAGE_IGNORE_INSERTS,
                             nullptr, code, 0, (wchar_t*)&buf, 0, nullptr);
    std::wstring text = n ? Trim(std::wstring(buf, n)) : L"";
    if (buf) LocalFree(buf);
    wchar_t num[24];
    swprintf_s(num, L"0x%X", (unsigned)code);
    return text.empty() ? std::wstring(num) : text + L" (" + num + L")";
}

void Log(const wchar_t* fmt, ...)
{
    static std::mutex lock;
    va_list ap;
    va_start(ap, fmt);
    int n = _vscwprintf(fmt, ap);
    va_end(ap);
    if (n < 0) return;
    std::wstring msg(n + 1, L'\0');
    va_start(ap, fmt);
    vswprintf_s(msg.data(), msg.size(), fmt, ap);
    va_end(ap);
    msg.resize(n);

    SYSTEMTIME t;
    GetLocalTime(&t);
    wchar_t head[64];
    swprintf_s(head, L"%04d-%02d-%02d %02d:%02d:%02d [%lu] ", t.wYear, t.wMonth, t.wDay, t.wHour, t.wMinute, t.wSecond, GetCurrentProcessId());
    std::string line = Utf8(head + msg + L"\r\n");

    std::lock_guard g(lock);
    std::wstring file = paths::LogFile();
    WIN32_FILE_ATTRIBUTE_DATA fa;
    if (GetFileAttributesExW(file.c_str(), GetFileExInfoStandard, &fa) && fa.nFileSizeLow > 1'000'000)
        MoveFileExW(file.c_str(), (file + L".old").c_str(), MOVEFILE_REPLACE_EXISTING);
    Handle h(CreateFileW(file.c_str(), FILE_APPEND_DATA, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr, OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr));
    DWORD w;
    if (h) WriteFile(h.get(), line.data(), (DWORD)line.size(), &w, nullptr);
}

namespace paths
{
    static std::wstring Known(REFKNOWNFOLDERID id)
    {
        PWSTR p = nullptr;
        std::wstring r;
        if (SUCCEEDED(SHGetKnownFolderPath(id, 0, nullptr, &p))) r = p;
        CoTaskMemFree(p);
        return r;
    }

    std::wstring Exe()
    {
        std::wstring p(32768, L'\0');
        p.resize(GetModuleFileNameW(nullptr, p.data(), (DWORD)p.size()));
        return p;
    }

    std::wstring InstallDir() { return Known(FOLDERID_ProgramFiles) + L"\\APart"; }
    std::wstring InstalledExe() { return InstallDir() + L"\\APart.exe"; }

    std::wstring DataDir()
    {
        static const std::wstring dir = [] {
            wchar_t env[MAX_PATH * 2];
            DWORD n = GetEnvironmentVariableW(L"APART_DATA_DIR", env, ARRAYSIZE(env));
            return n > 0 && n < ARRAYSIZE(env) ? std::wstring(env, n) : Known(FOLDERID_ProgramData) + L"\\APart";
        }();
        return dir;
    }

    std::wstring ConfigFile() { return DataDir() + L"\\config.json"; }
    std::wstring LogFile() { return DataDir() + L"\\log.txt"; }

    std::wstring System32(const wchar_t* file)
    {
        wchar_t d[MAX_PATH];
        GetSystemDirectoryW(d, MAX_PATH);
        return std::wstring(d) + L"\\" + file;
    }

    std::wstring FileName(const std::wstring& p)
    {
        size_t i = p.find_last_of(L"\\/");
        return i == std::wstring::npos ? p : p.substr(i + 1);
    }

    std::wstring DirName(const std::wstring& p)
    {
        size_t i = p.find_last_of(L"\\/");
        return i == std::wstring::npos ? L"" : p.substr(0, i);
    }

    bool Exists(const std::wstring& p) { return GetFileAttributesW(p.c_str()) != INVALID_FILE_ATTRIBUTES; }
}

ProcessResult RunProcess(std::wstring cmd, DWORD timeoutMs)
{
    ProcessResult r;
    SECURITY_ATTRIBUTES sa = { sizeof(sa), nullptr, TRUE };
    HANDLE rd = nullptr, wr = nullptr;
    if (!CreatePipe(&rd, &wr, &sa, 0)) return r;
    Handle readEnd(rd), writeEnd(wr);
    SetHandleInformation(rd, HANDLE_FLAG_INHERIT, 0);

    SIZE_T size = 0;
    InitializeProcThreadAttributeList(nullptr, 1, 0, &size);
    Bytes attrBuf(size);
    auto* attrs = (LPPROC_THREAD_ATTRIBUTE_LIST)attrBuf.data();
    if (!InitializeProcThreadAttributeList(attrs, 1, 0, &size)) return r;
    UpdateProcThreadAttribute(attrs, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST, &wr, sizeof(wr), nullptr, nullptr);

    STARTUPINFOEXW si = {};
    si.StartupInfo.cb = sizeof(si);
    si.StartupInfo.dwFlags = STARTF_USESTDHANDLES;
    si.StartupInfo.hStdOutput = si.StartupInfo.hStdError = wr;
    si.lpAttributeList = attrs;
    PROCESS_INFORMATION pi = {};
    BOOL ok = CreateProcessW(nullptr, cmd.data(), nullptr, nullptr, TRUE,
                             CREATE_NO_WINDOW | EXTENDED_STARTUPINFO_PRESENT, nullptr, nullptr, &si.StartupInfo, &pi);
    DWORD err = GetLastError();
    DeleteProcThreadAttributeList(attrs);
    if (!ok)
    {
        Log(L"run failed: %s: %s", cmd.c_str(), WinError(err).c_str());
        return r;
    }
    Handle process(pi.hProcess), thread(pi.hThread);
    writeEnd.reset();
    std::thread reader([&] {
        char buf[4096];
        DWORD n;
        while (ReadFile(rd, buf, sizeof(buf), &n, nullptr) && n > 0) r.output.append(buf, n);
    });
    if (WaitForSingleObject(pi.hProcess, timeoutMs) != WAIT_OBJECT_0) TerminateProcess(pi.hProcess, 1);
    for (int i = 0; WaitForSingleObject(reader.native_handle(), 100) == WAIT_TIMEOUT; i++)
        if (i >= 20) CancelSynchronousIo(reader.native_handle());
    reader.join();
    DWORD code = 0;
    GetExitCodeProcess(pi.hProcess, &code);
    r.code = (int)code;
    return r;
}

bool StartDetached(std::wstring cmd)
{
    STARTUPINFOW si = { sizeof(si) };
    si.dwFlags = STARTF_USESHOWWINDOW;
    si.wShowWindow = SW_HIDE;
    PROCESS_INFORMATION pi = {};
    if (!CreateProcessW(nullptr, cmd.data(), nullptr, nullptr, FALSE, CREATE_NO_WINDOW, nullptr, nullptr, &si, &pi)) return false;
    CloseHandle(pi.hThread);
    CloseHandle(pi.hProcess);
    return true;
}

static std::wstring Base64(const void* data, size_t size)
{
    static const wchar_t* abc = L"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    auto* p = (const uint8_t*)data;
    std::wstring r;
    r.reserve((size + 2) / 3 * 4);
    for (size_t i = 0; i < size; i += 3)
    {
        uint32_t v = p[i] << 16 | (i + 1 < size ? p[i + 1] << 8 : 0) | (i + 2 < size ? p[i + 2] : 0);
        r += abc[v >> 18];
        r += abc[v >> 12 & 63];
        r += i + 1 < size ? abc[v >> 6 & 63] : L'=';
        r += i + 2 < size ? abc[v & 63] : L'=';
    }
    return r;
}

std::wstring RunPowerShell(const std::wstring& script, DWORD timeoutMs)
{
    std::wstring full = L"[Console]::OutputEncoding = [Text.Encoding]::UTF8; $ProgressPreference = 'SilentlyContinue'; " + script;
    auto r = RunProcess(L"\"" + paths::System32(L"WindowsPowerShell\\v1.0\\powershell.exe") +
                        L"\" -NoProfile -NonInteractive -ExecutionPolicy Bypass -OutputFormat Text -EncodedCommand " +
                        Base64(full.data(), full.size() * sizeof(wchar_t)), timeoutMs);
    return Trim(Wide(r.output));
}

bool ReadFileBytes(const std::wstring& path, Bytes& out)
{
    Handle h(CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr, OPEN_EXISTING, 0, nullptr));
    if (!h) return false;
    LARGE_INTEGER size;
    if (!GetFileSizeEx(h.get(), &size) || size.QuadPart > 512LL * 1024 * 1024) return false;
    out.resize((size_t)size.QuadPart);
    size_t got = 0;
    while (got < out.size())
    {
        DWORD n = 0;
        if (!ReadFile(h.get(), out.data() + got, (DWORD)std::min<size_t>(out.size() - got, 1 << 24), &n, nullptr) || n == 0) return false;
        got += n;
    }
    return true;
}

bool WriteFileBytes(const std::wstring& path, const void* data, size_t size)
{
    Handle h(CreateFileW(path.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr));
    if (!h) return false;
    DWORD w = 0;
    return size == 0 || (WriteFile(h.get(), data, (DWORD)size, &w, nullptr) && w == size);
}

std::string_view Resource(int id)
{
    HMODULE m = GetModuleHandleW(nullptr);
    HRSRC r = FindResourceW(m, MAKEINTRESOURCEW(id), RT_RCDATA);
    if (!r) return {};
    HGLOBAL g = LoadResource(m, r);
    return g ? std::string_view((const char*)LockResource(g), SizeofResource(m, r)) : std::string_view();
}

std::wstring RegString(HKEY root, const std::wstring& key, const wchar_t* name)
{
    DWORD size = 0;
    if (RegGetValueW(root, key.c_str(), name, RRF_RT_REG_SZ | RRF_RT_REG_EXPAND_SZ, nullptr, nullptr, &size) != ERROR_SUCCESS) return {};
    std::wstring r(size / sizeof(wchar_t) + 1, L'\0');
    size = (DWORD)(r.size() * sizeof(wchar_t));
    if (RegGetValueW(root, key.c_str(), name, RRF_RT_REG_SZ | RRF_RT_REG_EXPAND_SZ, nullptr, r.data(), &size) != ERROR_SUCCESS) return {};
    r.resize(wcsnlen(r.data(), r.size()));
    return r;
}

DWORD RegDword(HKEY root, const std::wstring& key, const wchar_t* name, DWORD def)
{
    DWORD v = 0, size = sizeof(v);
    return RegGetValueW(root, key.c_str(), name, RRF_RT_REG_DWORD, nullptr, &v, &size) == ERROR_SUCCESS ? v : def;
}

bool RegSet(HKEY root, const std::wstring& key, const wchar_t* name, const std::wstring& value)
{
    return RegSetKeyValueW(root, key.c_str(), name, REG_SZ, value.c_str(), (DWORD)((value.size() + 1) * sizeof(wchar_t))) == ERROR_SUCCESS;
}

bool RegSet(HKEY root, const std::wstring& key, const wchar_t* name, DWORD value)
{
    return RegSetKeyValueW(root, key.c_str(), name, REG_DWORD, &value, sizeof(value)) == ERROR_SUCCESS;
}

std::wstring HostName()
{
    wchar_t buf[256];
    DWORD n = ARRAYSIZE(buf);
    return GetComputerNameW(buf, &n) ? std::wstring(buf, n) : L"PC";
}

bool SetClipboard(const std::wstring& text)
{
    for (int i = 0; i < 10; i++)
    {
        if (!OpenClipboard(nullptr)) { Sleep(30); continue; }
        EmptyClipboard();
        size_t bytes = (text.size() + 1) * sizeof(wchar_t);
        HGLOBAL g = GlobalAlloc(GMEM_MOVEABLE, bytes);
        bool ok = false;
        if (g)
        {
            memcpy(GlobalLock(g), text.c_str(), bytes);
            GlobalUnlock(g);
            ok = SetClipboardData(CF_UNICODETEXT, g) != nullptr;
            if (!ok) GlobalFree(g);
        }
        CloseClipboard();
        return ok;
    }
    return false;
}
