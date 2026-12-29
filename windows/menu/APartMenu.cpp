#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <shobjidl_core.h>
#include <shlwapi.h>
#include <string>
#include <new>

#pragma comment(lib, "ole32.lib")
#pragma comment(lib, "shlwapi.lib")
#pragma comment(lib, "shell32.lib")
#pragma comment(lib, "advapi32.lib")

static const CLSID CLSID_APartSend = { 0x5163a910, 0xf135, 0x472f, { 0x93, 0xc1, 0x91, 0xe6, 0x1a, 0x96, 0x06, 0x80 } };

static HMODULE g_module = nullptr;
static LONG g_refs = 0;

static std::wstring ModuleDir()
{
    wchar_t path[MAX_PATH * 2];
    DWORD n = GetModuleFileNameW(g_module, path, ARRAYSIZE(path));
    std::wstring p(path, n);
    size_t slash = p.find_last_of(L"\\/");
    return slash == std::wstring::npos ? L"" : p.substr(0, slash + 1);
}

#ifndef APART_AGENT_PIPE
#define APART_AGENT_PIPE L"\\\\.\\pipe\\APart.Agent"
#endif

static bool PhoneConnected()
{
    const wchar_t* name = APART_AGENT_PIPE;
    HANDLE h = INVALID_HANDLE_VALUE;
    for (int attempt = 0; attempt < 3 && h == INVALID_HANDLE_VALUE; attempt++)
    {
        h = CreateFileW(name, GENERIC_READ | GENERIC_WRITE, 0, nullptr, OPEN_EXISTING, 0, nullptr);
        if (h != INVALID_HANDLE_VALUE) break;
        if (GetLastError() != ERROR_PIPE_BUSY || !WaitNamedPipeW(name, 150)) return false;
    }
    if (h == INVALID_HANDLE_VALUE) return false;

    bool connected = false;
    const char req[] = "status\n";
    DWORD written = 0;
    if (WriteFile(h, req, sizeof(req) - 1, &written, nullptr))
    {
        std::string resp;
        char buf[512];
        DWORD read = 0;
        while (resp.find('\n') == std::string::npos && resp.size() < 8192 &&
               ReadFile(h, buf, sizeof(buf), &read, nullptr) && read > 0)
            resp.append(buf, read);
        connected = resp.find("\"connected\":true") != std::string::npos;
    }
    CloseHandle(h);
    return connected;
}

static const wchar_t* Title()
{
    wchar_t lang[16] = L"en";
    DWORD size = sizeof(lang);
    RegGetValueW(HKEY_LOCAL_MACHINE, L"SOFTWARE\\APart", L"Language", RRF_RT_REG_SZ, nullptr, lang, &size);
    if (_wcsicmp(lang, L"ru") == 0) return L"Отправить на телефон";
    if (_wcsicmp(lang, L"es") == 0) return L"Enviar al teléfono";
    if (_wcsicmp(lang, L"pt") == 0) return L"Enviar para o celular";
    return L"Send to phone";
}

class SendCommand final : public IExplorerCommand
{
    LONG m_refs = 1;

public:
    SendCommand() { InterlockedIncrement(&g_refs); }
    ~SendCommand() { InterlockedDecrement(&g_refs); }

    IFACEMETHODIMP QueryInterface(REFIID riid, void** ppv) override
    {
        if (!ppv) return E_POINTER;
        if (riid == IID_IUnknown || riid == IID_IExplorerCommand)
        {
            *ppv = static_cast<IExplorerCommand*>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    IFACEMETHODIMP_(ULONG) AddRef() override { return InterlockedIncrement(&m_refs); }
    IFACEMETHODIMP_(ULONG) Release() override
    {
        LONG r = InterlockedDecrement(&m_refs);
        if (r == 0) delete this;
        return r;
    }

    IFACEMETHODIMP GetTitle(IShellItemArray*, LPWSTR* name) override { return SHStrDupW(Title(), name); }

    IFACEMETHODIMP GetIcon(IShellItemArray*, LPWSTR* icon) override
    {
        std::wstring s = ModuleDir() + L"APart.exe,0";
        return SHStrDupW(s.c_str(), icon);
    }

    IFACEMETHODIMP GetToolTip(IShellItemArray*, LPWSTR* tip) override { *tip = nullptr; return E_NOTIMPL; }
    IFACEMETHODIMP GetCanonicalName(GUID* guid) override { *guid = CLSID_APartSend; return S_OK; }
    IFACEMETHODIMP GetFlags(EXPCMDFLAGS* flags) override { *flags = ECF_DEFAULT; return S_OK; }
    IFACEMETHODIMP EnumSubCommands(IEnumExplorerCommand** e) override { *e = nullptr; return E_NOTIMPL; }

    IFACEMETHODIMP GetState(IShellItemArray* items, BOOL, EXPCMDSTATE* state) override
    {
        *state = ECS_HIDDEN;
        if (!items) return S_OK;
        DWORD count = 0;
        if (FAILED(items->GetCount(&count)) || count == 0) return S_OK;
        for (DWORD i = 0; i < count; i++)
        {
            IShellItem* it = nullptr;
            if (FAILED(items->GetItemAt(i, &it))) return S_OK;
            LPWSTR path = nullptr;
            HRESULT hr = it->GetDisplayName(SIGDN_FILESYSPATH, &path);
            it->Release();
            if (FAILED(hr) || !path) return S_OK;
            DWORD fa = GetFileAttributesW(path);
            CoTaskMemFree(path);
            if (fa == INVALID_FILE_ATTRIBUTES || (fa & FILE_ATTRIBUTE_DIRECTORY)) return S_OK;
        }
        if (PhoneConnected()) *state = ECS_ENABLED;
        return S_OK;
    }

    IFACEMETHODIMP Invoke(IShellItemArray* items, IBindCtx*) override
    {
        if (!items) return S_OK;
        std::wstring exe = ModuleDir() + L"APart.exe";
        std::wstring cmd = L"\"" + exe + L"\" --send";
        DWORD count = 0;
        items->GetCount(&count);
        for (DWORD i = 0; i < count; i++)
        {
            IShellItem* it = nullptr;
            if (FAILED(items->GetItemAt(i, &it))) continue;
            LPWSTR path = nullptr;
            if (SUCCEEDED(it->GetDisplayName(SIGDN_FILESYSPATH, &path)))
            {
                cmd += L" \"";
                cmd += path;
                cmd += L"\"";
                CoTaskMemFree(path);
            }
            it->Release();
        }

        STARTUPINFOW si = { sizeof(si) };
        PROCESS_INFORMATION pi = {};
        if (CreateProcessW(exe.c_str(), &cmd[0], nullptr, nullptr, FALSE, 0, nullptr, nullptr, &si, &pi))
        {
            CloseHandle(pi.hThread);
            CloseHandle(pi.hProcess);
        }
        return S_OK;
    }
};

class Factory final : public IClassFactory
{
    LONG m_refs = 1;

public:
    IFACEMETHODIMP QueryInterface(REFIID riid, void** ppv) override
    {
        if (!ppv) return E_POINTER;
        if (riid == IID_IUnknown || riid == IID_IClassFactory)
        {
            *ppv = static_cast<IClassFactory*>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    IFACEMETHODIMP_(ULONG) AddRef() override { return InterlockedIncrement(&m_refs); }
    IFACEMETHODIMP_(ULONG) Release() override
    {
        LONG r = InterlockedDecrement(&m_refs);
        if (r == 0) delete this;
        return r;
    }
    IFACEMETHODIMP CreateInstance(IUnknown* outer, REFIID riid, void** ppv) override
    {
        if (outer) return CLASS_E_NOAGGREGATION;
        auto* cmd = new (std::nothrow) SendCommand();
        if (!cmd) return E_OUTOFMEMORY;
        HRESULT hr = cmd->QueryInterface(riid, ppv);
        cmd->Release();
        return hr;
    }
    IFACEMETHODIMP LockServer(BOOL lock) override
    {
        if (lock) InterlockedIncrement(&g_refs); else InterlockedDecrement(&g_refs);
        return S_OK;
    }
};

extern "C" BOOL WINAPI DllMain(HINSTANCE inst, DWORD reason, LPVOID)
{
    if (reason == DLL_PROCESS_ATTACH)
    {
        g_module = inst;
        DisableThreadLibraryCalls(inst);
    }
    return TRUE;
}

STDAPI DllGetClassObject(REFCLSID clsid, REFIID riid, void** ppv)
{
    if (!ppv) return E_POINTER;
    *ppv = nullptr;
    if (clsid != CLSID_APartSend) return CLASS_E_CLASSNOTAVAILABLE;
    auto* f = new (std::nothrow) Factory();
    if (!f) return E_OUTOFMEMORY;
    HRESULT hr = f->QueryInterface(riid, ppv);
    f->Release();
    return hr;
}

STDAPI DllCanUnloadNow()
{
    return g_refs == 0 ? S_OK : S_FALSE;
}
