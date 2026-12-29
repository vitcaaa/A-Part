#include "uploads.h"
#include <shlobj.h>
#include <wtsapi32.h>

namespace
{
    struct AsUser
    {
        bool on;
        explicit AsUser(HANDLE token) : on(token != nullptr)
        {
            if (on && !ImpersonateLoggedOnUser(token)) throw Error(L"ImpersonateLoggedOnUser: " + WinError(GetLastError()));
        }
        ~AsUser() { if (on) RevertToSelf(); }
    };

    std::wstring Sanitize(std::wstring name, Lang l)
    {
        for (auto& c : name) if (c < 32 || wcschr(L"/\\:*?\"<>|", c)) c = L'_';
        name = Trim(name);
        while (!name.empty() && (name.back() == L'.' || name.back() == L' ')) name.pop_back();
        if (name.empty()) name = T(l, S::UpDefaultName);
        if (name.size() > 180) name.resize(180);
        return name;
    }

    std::wstring Unique(const std::wstring& path)
    {
        if (!paths::Exists(path)) return path;
        size_t slash = path.find_last_of(L'\\'), dot = path.find_last_of(L'.');
        if (dot == std::wstring::npos || dot <= slash + 1) dot = path.size();
        for (int n = 2;; n++)
        {
            std::wstring p = path.substr(0, dot) + L" (" + std::to_wstring(n) + L")" + path.substr(dot);
            if (!paths::Exists(p)) return p;
        }
    }

    bool IsSystem()
    {
        Handle t;
        BYTE buf[256];
        DWORD n;
        return OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, t.put()) && GetTokenInformation(t.get(), TokenUser, buf, sizeof(buf), &n) &&
               IsWellKnownSid(((TOKEN_USER*)buf)->User.Sid, WinLocalSystemSid);
    }
}

bool UploadReceiver::Prepare(std::wstring& error)
{
    if (!desktop_.empty()) return true;
    if (IsSystem())
    {
        DWORD session = 0;
        if (!ProcessIdToSessionId(GetCurrentProcessId(), &session) || !WTSQueryUserToken(session, token_.put()))
        {
            error = T(lang, S::UpNoUser);
            return false;
        }
    }
    else
    {
        wchar_t env[MAX_PATH * 2];
        DWORD n = GetEnvironmentVariableW(L"APART_UPLOAD_DIR", env, ARRAYSIZE(env));
        if (n > 0 && n < ARRAYSIZE(env)) desktop_.assign(env, n);
    }
    if (desktop_.empty())
    {
        PWSTR p = nullptr;
        if (SUCCEEDED(SHGetKnownFolderPath(FOLDERID_Desktop, 0, token_.get(), &p))) desktop_ = p;
        CoTaskMemFree(p);
    }
    AsUser user(token_.get());
    if (desktop_.empty() || !paths::Exists(desktop_))
    {
        desktop_.clear();
        error = T(lang, S::UpNoDesktop);
        return false;
    }
    return true;
}

void UploadReceiver::Begin(uint32_t id, int64_t size, const std::string& name)
{
    std::wstring err;
    if (!Prepare(err)) { result_(id, false, err); return; }
    Upload u;
    u.size = size;
    DWORD code = 0;
    {
        AsUser user(token_.get());
        ULARGE_INTEGER avail;
        if (size < 0 || (GetDiskFreeSpaceExW(desktop_.c_str(), &avail, nullptr, nullptr) && avail.QuadPart < (ULONGLONG)size + (64ull << 20)))
            err = T(lang, S::UpNoSpace);
        else
        {
            u.final = Unique(desktop_ + L"\\" + Sanitize(Wide(name), lang));
            u.tmp = Unique(u.final + L".apart-part");
            u.file.reset(CreateFileW(u.tmp.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_NEW, FILE_ATTRIBUTE_HIDDEN, nullptr));
            code = GetLastError();
        }
    }
    if (!err.empty()) { result_(id, false, err); return; }
    if (!u.file) { result_(id, false, T(lang, S::UpCantCreate, { WinError(code) })); return; }
    Log(L"upload start: %s (%lld bytes)", paths::FileName(u.final).c_str(), size);
    ups_[id] = std::move(u);
}

void UploadReceiver::Chunk(uint32_t id, const uint8_t* data, size_t len)
{
    auto it = ups_.find(id);
    if (it == ups_.end()) return;
    Upload& u = it->second;
    if (u.received + (int64_t)len > u.size) { Abort(id, T(lang, S::UpWriteError, { T(lang, S::UpTooMuch) })); return; }
    DWORD w = 0;
    if (!WriteFile(u.file.get(), data, (DWORD)len, &w, nullptr) || w != len)
    {
        Abort(id, T(lang, S::UpWriteError, { WinError(GetLastError()) }));
        return;
    }
    u.received += len;
}

void UploadReceiver::End(uint32_t id, bool ok)
{
    auto it = ups_.find(id);
    if (it == ups_.end()) return;
    Upload u = std::move(it->second);
    ups_.erase(it);
    u.file.reset();
    if (!ok) { Remove(u.tmp); Log(L"upload cancelled by the phone"); return; }
    if (u.received != u.size) { Remove(u.tmp); result_(id, false, T(lang, S::UpIncomplete)); return; }
    std::wstring final;
    DWORD code = 0;
    {
        AsUser user(token_.get());
        final = Unique(u.final);
        if (MoveFileExW(u.tmp.c_str(), final.c_str(), 0)) SetFileAttributesW(final.c_str(), FILE_ATTRIBUTE_NORMAL);
        else code = GetLastError();
    }
    if (code) { Remove(u.tmp); result_(id, false, T(lang, S::UpCantSave, { WinError(code) })); return; }
    Log(L"upload saved: %s", final.c_str());
    std::wstring shortName = paths::FileName(final);
    result_(id, true, shortName);
    saved_(shortName);
}

void UploadReceiver::Abort(uint32_t id, const std::wstring& text)
{
    auto it = ups_.find(id);
    it->second.file.reset();
    Remove(it->second.tmp);
    ups_.erase(it);
    result_(id, false, text);
}

void UploadReceiver::Remove(const std::wstring& path)
{
    try { AsUser user(token_.get()); DeleteFileW(path.c_str()); }
    catch (const Error& e) { Log(L"upload cleanup: %s", e.text.c_str()); }
}

UploadReceiver::~UploadReceiver()
{
    for (auto& [id, u] : ups_) { u.file.reset(); Remove(u.tmp); }
}
