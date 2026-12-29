#include "service.h"
#include "common.h"
#include <tlhelp32.h>
#include <userenv.h>
#include <wtsapi32.h>

#pragma comment(lib, "userenv.lib")
#pragma comment(lib, "wtsapi32.lib")

namespace
{
    SERVICE_STATUS_HANDLE g_status;
    std::atomic<bool> g_stop{ false };
    HANDLE g_stopEvent, g_wake;

    void ForEachInstance(const std::function<bool(DWORD pid)>& visit)
    {
        Handle snap(CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0));
        PROCESSENTRY32W p = { sizeof(p) };
        if (!snap) return;
        for (BOOL ok = Process32FirstW(snap.get(), &p); ok; ok = Process32NextW(snap.get(), &p))
            if (IEquals(p.szExeFile, L"APart.exe") && p.th32ProcessID != GetCurrentProcessId() && !visit(p.th32ProcessID)) return;
    }

    void Kill(HANDLE process)
    {
        if (process && TerminateProcess(process, 0)) WaitForSingleObject(process, 3000);
    }

    Handle StartInSession(DWORD session, const wchar_t* args, bool asUser)
    {
        Handle src, token;
        if (asUser ? !WTSQueryUserToken(session, src.put()) : !OpenProcessToken(GetCurrentProcess(), TOKEN_ALL_ACCESS, src.put())) return {};
        if (!DuplicateTokenEx(src.get(), TOKEN_ALL_ACCESS, nullptr, SecurityImpersonation, TokenPrimary, token.put())) return {};
        bool uiAccess = false;
        if (!asUser)
        {
            if (!SetTokenInformation(token.get(), TokenSessionId, &session, sizeof(session))) return {};
            DWORD on = 1;
            uiAccess = SetTokenInformation(token.get(), TokenUIAccess, &on, sizeof(on));
            if (!uiAccess) Log(L"UIAccess for the agent: %s", WinError(GetLastError()).c_str());
        }
        void* env = nullptr;
        CreateEnvironmentBlock(&env, token.get(), FALSE);
        std::wstring exe = paths::Exe(), cmd = L"\"" + exe + L"\" " + args, dir = paths::DirName(exe);
        wchar_t desktop[] = L"winsta0\\default";
        STARTUPINFOW si = { sizeof(si) };
        si.lpDesktop = desktop;
        PROCESS_INFORMATION pi = {};
        for (;;)
        {
            if (CreateProcessAsUserW(token.get(), exe.c_str(), cmd.data(), nullptr, nullptr, FALSE,
                                     CREATE_UNICODE_ENVIRONMENT | CREATE_NO_WINDOW | NORMAL_PRIORITY_CLASS, env, dir.c_str(), &si, &pi))
            {
                CloseHandle(pi.hThread);
                break;
            }
            DWORD err = GetLastError(), off = 0;
            Log(L"CreateProcessAsUser(%s)%s: %s", args, uiAccess ? L" with UIAccess" : L"", WinError(err).c_str());
            if (!uiAccess || !SetTokenInformation(token.get(), TokenUIAccess, &off, sizeof(off))) break;
            uiAccess = false;
        }
        if (env) DestroyEnvironmentBlock(env);
        return Handle(pi.hProcess);
    }

    struct Child
    {
        Handle process;
        DWORD session = MAXDWORD;
        ULONGLONG next = 0;
        int crashes = 0;
        bool Alive() const { return process && WaitForSingleObject(process.get(), 0) == WAIT_TIMEOUT; }
        void Move(DWORD s) { Kill(process.get()); process.reset(); session = s; next = 0; crashes = 0; }
    };

    void Watchdog()
    {
        Child agent, tray;
        HANDLE events[] = { g_stopEvent, g_wake };
        do
        {
            DWORD sid = WTSGetActiveConsoleSessionId();
            if (sid == MAXDWORD || sid == 0) continue;
            ULONGLONG now = GetTickCount64();

            if (agent.session != sid) agent.Move(sid);
            if (!agent.Alive() && now >= agent.next)
            {
                if (agent.process) agent.crashes++;
                agent.process = StartInSession(sid, L"--agent", false);
                Log(L"agent started in session %u, pid %u", sid, agent.process ? GetProcessId(agent.process.get()) : 0);
                agent.next = now + std::min(30, 1 + agent.crashes * 2) * 1000ull;
            }

            if (tray.session != sid) tray.Move(sid);
            if (!tray.Alive() && now >= tray.next)
            {
                tray.process.reset();
                DWORD agentPid = agent.process ? GetProcessId(agent.process.get()) : 0;
                ForEachInstance([&](DWORD pid) {
                    DWORD s = 0;
                    if (pid != agentPid && ProcessIdToSessionId(pid, &s) && s == sid)
                        tray.process = Handle(OpenProcess(SYNCHRONIZE | PROCESS_TERMINATE | PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid));
                    return !tray.process;
                });
                if (!tray.process) tray.process = StartInSession(sid, L"--tray", true);
                tray.next = now + (tray.process ? 10'000 : 2'000);
            }
        } while (WaitForMultipleObjects(2, events, FALSE, 1000) != WAIT_OBJECT_0);
    }

    void Report(DWORD state, DWORD waitHint = 0)
    {
        static DWORD checkpoint = 0;
        SERVICE_STATUS s = { SERVICE_WIN32_OWN_PROCESS, state };
        s.dwControlsAccepted = state == SERVICE_RUNNING ? SERVICE_ACCEPT_STOP | SERVICE_ACCEPT_SHUTDOWN | SERVICE_ACCEPT_SESSIONCHANGE : 0;
        s.dwWaitHint = waitHint;
        s.dwCheckPoint = state == SERVICE_RUNNING || state == SERVICE_STOPPED ? 0 : ++checkpoint;
        SetServiceStatus(g_status, &s);
    }

    DWORD WINAPI Control(DWORD control, DWORD, void*, void*)
    {
        switch (control)
        {
        case SERVICE_CONTROL_STOP:
        case SERVICE_CONTROL_SHUTDOWN:
            Report(SERVICE_STOP_PENDING, 40'000);
            SetEvent(g_stopEvent);
            return NO_ERROR;
        case SERVICE_CONTROL_SESSIONCHANGE: SetEvent(g_wake); return NO_ERROR;
        case SERVICE_CONTROL_INTERROGATE: return NO_ERROR;
        }
        return ERROR_CALL_NOT_IMPLEMENTED;
    }

    void WINAPI ServiceMain(DWORD, LPWSTR*)
    {
        g_stopEvent = CreateEventW(nullptr, TRUE, FALSE, nullptr);
        g_wake = CreateEventW(nullptr, FALSE, FALSE, nullptr);
        g_status = RegisterServiceCtrlHandlerExW(kServiceName, Control, nullptr);
        if (!g_status) return;
        Report(SERVICE_RUNNING);
        Log(L"service %s start", kVersion);
        Watchdog();
        KillOtherInstances();
        Log(L"service stop");
        Report(SERVICE_STOPPED);
    }
}

void KillOtherInstances()
{
    ForEachInstance([](DWORD pid) {
        Handle h(OpenProcess(PROCESS_TERMINATE | SYNCHRONIZE, FALSE, pid));
        Kill(h.get());
        return true;
    });
}

int RunService()
{
    SERVICE_TABLE_ENTRYW table[] = { { (LPWSTR)kServiceName, ServiceMain }, { nullptr, nullptr } };
    return StartServiceCtrlDispatcherW(table) ? 0 : 1;
}
