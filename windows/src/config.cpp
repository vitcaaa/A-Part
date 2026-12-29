#include "config.h"
#include "crypto.h"
#include "json.h"
#include <aclapi.h>
#include <sddl.h>

Config Config::Load()
{
    Config c;
    Bytes data;
    Json j;
    if (ReadFileBytes(paths::ConfigFile(), data) && Json::Parse({ (const char*)data.data(), data.size() }, j))
    {
        c.code = j.Str("Code");
        int port = (int)j.Num("Port", kDefaultPort);
        if (port > 0 && port <= kMaxPort) c.port = port;
        c.lockAllowed = !j.Get("LockAllowed") || j.Flag("LockAllowed");
        if (!c.HasCode()) c.code.clear();
    }
    return c;
}

bool Config::Save() const
{
    CreateDirectoryW(paths::DataDir().c_str(), nullptr);
    std::string text = "{\r\n  \"Code\": " + JsonStr(code) + ",\r\n  \"Port\": " + std::to_string(port) +
                       ",\r\n  \"LockAllowed\": " + (lockAllowed ? "true" : "false") + "\r\n}";
    std::wstring file = paths::ConfigFile(), tmp = file + L".tmp";
    return WriteFileBytes(tmp, text.data(), text.size()) && MoveFileExW(tmp.c_str(), file.c_str(), MOVEFILE_REPLACE_EXISTING);
}

std::string Config::NewCode()
{
    static const std::string_view abc = "ABCDEFGHJKMNPQRSTUVWXYZ23456789";
    std::string s;
    for (int i = 0; i < 10; i++)
    {
        uint8_t b;
        do crypto::Random(&b, 1); while (b >= 256 / abc.size() * abc.size());
        if (i > 0 && i % 5 == 0) s += '-';
        s += abc[b % abc.size()];
    }
    return s;
}

std::string Config::Normalize(std::string_view code)
{
    std::string r;
    for (char c : code)
    {
        if (c >= 'a' && c <= 'z') c -= 32;
        if ((c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')) r += c;
    }
    return r;
}

void Config::LockDownDataDir()
{
    std::wstring dir = paths::DataDir();
    CreateDirectoryW(dir.c_str(), nullptr);
    PSECURITY_DESCRIPTOR sd = nullptr;
    if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(L"D:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)", SDDL_REVISION_1, &sd, nullptr))
        throw Error(WinError(GetLastError()));
    BOOL present = FALSE, def = FALSE;
    PACL dacl = nullptr;
    GetSecurityDescriptorDacl(sd, &present, &dacl, &def);
    DWORD err = SetNamedSecurityInfoW(dir.data(), SE_FILE_OBJECT, DACL_SECURITY_INFORMATION | PROTECTED_DACL_SECURITY_INFORMATION,
                                      nullptr, nullptr, dacl, nullptr);
    LocalFree(sd);
    if (err != ERROR_SUCCESS) throw Error(WinError(err));
}
