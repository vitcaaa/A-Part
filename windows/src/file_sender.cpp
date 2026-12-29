#include "file_sender.h"
#include "json.h"
#include "pipe_io.h"
#include "ui.h"

static std::wstring SendOne(const std::wstring& path)
{
    DWORD attr = GetFileAttributesW(path.c_str());
    if (attr == INVALID_FILE_ATTRIBUTES) return T(S::SendNotFound);
    if (attr & FILE_ATTRIBUTE_DIRECTORY) return T(S::SendFolder);
    Handle file(CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr, OPEN_EXISTING,
                            FILE_FLAG_SEQUENTIAL_SCAN, nullptr));
    LARGE_INTEGER size;
    if (!file || !GetFileSizeEx(file.get(), &size)) return T(S::SendCantOpen, { WinError(GetLastError()) });

    Handle pipe(pipeio::Connect(kFilePipeName, 3000));
    if (!pipe) return T(S::ServiceSilent);
    uint8_t status;
    std::wstring text;
    if (!pipeio::WriteBlob(pipe.get(), "{\"name\":" + JsonStr(paths::FileName(path)) + ",\"size\":" + std::to_string(size.QuadPart) + "}") ||
        !pipeio::ReadStatus(pipe.get(), status, text)) return T(S::ServiceSilent);
    if (status != 1) return text;

    auto answered = [&] { DWORD n = 0; return !PeekNamedPipe(pipe.get(), nullptr, 0, nullptr, &n, nullptr) || n > 0; };
    Bytes buf(1 << 20);
    for (int64_t left = size.QuadPart; left > 0 && !answered();)
    {
        DWORD n = 0;
        if (!ReadFile(file.get(), buf.data(), (DWORD)std::min<int64_t>((int64_t)buf.size(), left), &n, nullptr) || n == 0) return T(S::SendIncomplete);
        if (!pipeio::WriteAll(pipe.get(), buf.data(), n)) break;
        left -= n;
    }
    for (ULONGLONG end = GetTickCount64() + 120'000; !answered(); Sleep(20))
        if (GetTickCount64() > end) return T(S::SendNoConfirm);
    if (!pipeio::ReadStatus(pipe.get(), status, text)) return T(S::SendInterrupted);
    return status == 0 ? text : L"";
}

int SendFiles(const std::vector<std::wstring>& files)
{
    LoadUiLang();
    int rc = 0;
    for (auto& f : files)
    {
        std::wstring err = SendOne(f);
        if (err.empty()) continue;
        rc = 1;
        ui::Message(T(S::SendFailedTitle, { paths::FileName(f) }), err, ui::Icon::Warning);
    }
    return rc;
}
