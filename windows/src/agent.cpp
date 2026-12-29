#include "agent.h"
#include "capture.h"
#include "config.h"
#include "crypto.h"
#include "i18n.h"
#include "input.h"
#include "installer.h"
#include "json.h"
#include "network_info.h"
#include "pipe_io.h"
#include "screen_lock.h"
#include "uploads.h"
#include "video_encoder.h"
#include "virtual_display.h"
#include <map>
#include <mmsystem.h>
#include <mstcpip.h>
#include <powrprof.h>
#include <set>
#include <wtsapi32.h>

#pragma comment(lib, "winmm.lib")
#pragma comment(lib, "powrprof.lib")

namespace
{
    class Session;

    constexpr ULONGLONG kLockGraceMs = 3'000;
    constexpr ULONGLONG kSilenceMs = 5'000, kOldSilenceMs = 12'000;
    constexpr DWORD kReceiveMs = 15'000;

    struct FailInfo { int count = 0; ULONGLONG first = 0, banUntil = 0; };

    struct Agent
    {
        Config cfg;
        std::mutex cfgLock;
        SOCKET listener = INVALID_SOCKET;
        std::mutex listenLock;
        InputInjector input;
        std::unique_ptr<ScreenLock> lock;

        std::mutex mutex;
        std::shared_ptr<Session> current;
        std::map<std::string, FailInfo> fails;
        std::atomic<int> pending{ 0 };
        ULONGLONG lockReleaseAt = 0;
        bool lockSilent = false;
        bool lockHeld = false;

        int uploadCount = 0;
        std::wstring lastUpload;
        std::mutex fileGate;

        std::string Code() { std::lock_guard g(cfgLock); return Config::Normalize(cfg.code); }
        std::shared_ptr<Session> Current() { std::lock_guard g(mutex); return current; }
        int Port() { std::lock_guard g(cfgLock); return cfg.port; }
        bool LockAllowed() { std::lock_guard g(cfgLock); return cfg.lockAllowed; }
        bool LockHeld() { std::lock_guard g(mutex); return lockHeld; }

        void UpdateLock();
        std::wstring HoldLock(bool on, Lang l);
        std::string StatusJson();
        bool AllowLock(bool on);
        void LockReleased(std::function<std::wstring(Lang)> text);
        void Fail(const std::string& ip, const wchar_t* why);
        void Listen();
        std::string ChangePort(int port);
        void HandleConnection(SOCKET s);
        void ControlPipe();
        std::string Command(const std::string& cmd);
        void FilePipe();
        void HandleFile(HANDLE pipe);
        void LockTimer();
    };

    Agent* g;

    ULONGLONG Now() { return GetTickCount64(); }

    class Session : public std::enable_shared_from_this<Session>
    {
    public:
        std::wstring device;
        std::string ip;
        std::wstring since;
        std::atomic<bool> lockWanted{ true };
        std::atomic<Lang> lang{ Lang::Ru };

        Session(SOCKET s, std::unique_ptr<SecureChannel> ch, std::string addr)
            : ip(std::move(addr)), sock_(s), ch_(std::move(ch)),
              uploads_([this](uint32_t id, bool ok, const std::wstring& t) { Send(Writer(msg::UploadResult).U32(id).U8(ok).Str(Utf8(t)).b); },
                       [](const std::wstring& name) { std::lock_guard l(g->mutex); g->lastUpload = name; g->uploadCount++; })
        {
            SYSTEMTIME t;
            GetLocalTime(&t);
            wchar_t b[16];
            swprintf_s(b, L"%02d:%02d", t.wHour, t.wMinute);
            since = b;
        }

        void ApplyHello(const Bytes& m)
        {
            Json j;
            Json::Parse({ (const char*)m.data() + 1, m.size() - 1 }, j);
            Lang l;
            if (ParseLang(j.Str("lang"), l)) { lang = l; uploads_.lang = l; }
            device = Wide(j.Str("device"));
            if (device.size() > 40) device.resize(40);
            if (device.empty()) device = T(S::PhoneDefaultName);
            hello_ = true;
            if (j.Num("ping", 0) > 0) silence = kSilenceMs;
            if (auto* c = j.Get("codecs")) for (auto& i : c->items) clientCodecs_.insert(i.string);
            ApplySettings(j);
            hello_ = false;
            if (g->LockHeld()) lockWanted = true;
        }

        void Run()
        {
            auto self = shared_from_this();
            std::thread capture([self] { self->CaptureLoop(); });
            try { ReceiveLoop(); }
            catch (const ClosedError&) {}
            catch (const CryptoError&) { Log(L"session: bad frame"); }
            catch (const std::exception& e) { Log(L"session: %s", Wide(e.what()).c_str()); }
            stop_ = true;
            shutdown(sock_, SD_BOTH);
            if (onEnd) onEnd();
            capture.join();
        }

        std::function<void()> onEnd;
        std::atomic<ULONGLONG> heard{ GetTickCount64() };
        ULONGLONG silence = kOldSilenceMs;

        void SetLockWanted(bool on) { lockWanted = on; sendInfo_ = true; }

        void Kick(S reason) { Kick(T(lang, reason)); }

        void Kick(const std::wstring& reason)
        {
            try { ch_->Send(msg::Bye, Utf8(reason)); } catch (...) {}
            stop_ = true;
            shutdown(sock_, SD_BOTH);
        }

        void LockReleased(const std::wstring& text)
        {
            lockWanted = false;
            sendInfo_ = true;
            try { ch_->Send(msg::Notice, Utf8(text)); } catch (...) {}
        }

        uint8_t SendFile(const std::string& name, int64_t size, HANDLE src, std::wstring& text)
        {
            static std::atomic<uint32_t> seq{ 0 };
            const uint32_t id = ++seq;
            auto end = [&](bool ok) { Send(Writer(msg::FileEnd).U32(id).U8(ok).b); };
            try
            {
                Send(Writer(msg::FileBegin, 64 + name.size()).U32(id).U64((uint64_t)size).Str(name).b);
                constexpr size_t chunk = 256 * 1024;
                Bytes buf;
                for (int64_t left = size; left > 0;)
                {
                    if (stop_) { text = T(S::SendPhoneGone); return 0; }
                    if (FileCancelled(id)) { end(false); text = T(S::SendCancelled); return 2; }
                    size_t want = (size_t)std::min<int64_t>(chunk, left);
                    Writer w(msg::FileChunk, 5 + want);
                    w.U32(id);
                    buf = std::move(w.b);
                    buf.resize(5 + want);
                    if (!pipeio::ReadExact(src, buf.data() + 5, want)) { end(false); text = T(S::SendIncomplete); return 0; }
                    Send(buf);
                    left -= want;
                }
                end(true);
                return 1;
            }
            catch (const std::exception&) { text = T(S::SendPhoneGone); return 0; }
        }

    private:
        SOCKET sock_;
        std::unique_ptr<SecureChannel> ch_;
        std::atomic<bool> stop_{ false };
        bool hello_ = false;

        std::atomic<int> maxWidth_{ 1920 }, quality_{ 65 }, fps_{ 30 }, monitor_{ 0 }, bitrate_{ 0 }, codecPref_{ 0 };
        std::atomic<bool> reconfigure_{ true }, refresh_{ false }, sendInfo_{ true };
        std::set<std::string> clientCodecs_;
        std::string codec_ = "jpeg";
        std::wstring encoderName_;
        std::atomic<uint32_t> lastSent_{ 0 }, lastAcked_{ 0 };
        ULONGLONG lastSentAt_ = 0;

        std::mutex geoLock_;
        MonitorInfo mon_;
        int frameW_ = 1, frameH_ = 1;

        std::mutex cancelLock_;
        std::set<uint32_t> cancelled_;
        UploadReceiver uploads_;

        void Send(const Bytes& b) { ch_->Send(b); }

        bool FileCancelled(uint32_t id) { std::lock_guard l(cancelLock_); return cancelled_.erase(id) > 0; }

        void ApplySettings(const Json& j)
        {
            auto num = [&](const char* name, std::atomic<int>& v, int lo, int hi) {
                auto* f = j.Get(name);
                if (f && f->type == Json::Number) v = (int)std::clamp<double>(f->number, lo, hi);
            };
            if (auto* f = j.Get("maxWidth"); f && f->type == Json::Number)
                maxWidth_ = f->number <= 0 ? 0 : (int)std::clamp<double>(f->number, 640, 7680);
            num("quality", quality_, 20, 95);
            num("fps", fps_, 5, 60);
            num("monitor", monitor_, 0, 64);
            num("bitrate", bitrate_, 500, 80'000);
            if (int c = CodecIndex(j.Str("codec")); c >= 0) codecPref_ = c;
            if (auto* f = j.Get("screenLock"); f && f->type == Json::Bool)
            {
                const bool on = f->boolean && g->LockAllowed();
                if (f->boolean && !on && !hello_)
                    try { ch_->Send(msg::Notice, Utf8(T(lang, S::LockForbidden))); } catch (...) {}
                const bool changed = lockWanted.exchange(on) != on;
                if (!hello_ && g->Current().get() == this)
                {
                    if (changed) Log(L"screen lock turned %s from the phone", on ? L"on" : L"off");
                    if (!on && !j.Flag("closing")) { std::lock_guard l(g->mutex); g->lockHeld = false; }
                    g->UpdateLock();
                }
                sendInfo_ = true;
            }
            for (auto& f : j.fields) if (f.first != "screenLock") { reconfigure_ = true; break; }
        }

        void SendInfo(const std::vector<MonitorInfo>& monitors, int current)
        {
            auto b = [](bool v) { return v ? "true" : "false"; };
            std::string s = "{\"host\":" + JsonStr(HostName()) + ",\"version\":" + JsonStr(std::string_view(kVersionA)) + ",\"monitors\":[";
            for (auto& m : monitors)
                s += std::string(m.index ? "," : "") + "{\"index\":" + std::to_string(m.index) + ",\"width\":" + std::to_string(m.width) +
                     ",\"height\":" + std::to_string(m.height) + ",\"primary\":" + b(m.primary) + ",\"name\":" + JsonStr(m.name) + "}";
            s += "],\"monitor\":" + std::to_string(current) + ",\"nics\":" + NetworkAdaptersJson() + ",\"desktop\":" + JsonStr(desktop::Current()) +
                 ",\"codec\":" + JsonStr(codec_) + ",\"encoder\":" + JsonStr(encoderName_) + ",\"encoders\":[";
            for (size_t i = 0; i < VideoEncoder::Available().size(); i++) s += (i ? "," : "") + JsonStr(VideoEncoder::Available()[i]);
            s += std::string("],\"screenLock\":") + b(lockWanted) + ",\"lockAllowed\":" + b(g->LockAllowed()) + ",\"os\":\"windows\"}";
            ch_->Send(msg::Info, s);
        }

        static int DefaultBitrate(int width) { return width <= 1280 ? 2500 : width <= 1920 ? 6000 : width <= 2560 ? 12000 : 20000; }

        std::unique_ptr<VideoEncoder> CreateEncoder(const ScreenCapturer& cap)
        {
            int kbps = bitrate_ > 0 ? (int)bitrate_ : DefaultBitrate(cap.Width());
            auto& have = VideoEncoder::Available();
            std::vector<std::string> order;
            std::string pref = kCodecs[codecPref_];
            if (clientCodecs_.contains(pref) && std::find(have.begin(), have.end(), pref) != have.end()) order.push_back(pref);
            if (clientCodecs_.contains("h264") && (order.empty() || order[0] != "h264")) order.push_back("h264");
            for (auto& c : order)
            {
                std::wstring err;
                auto e = VideoEncoder::Create(c, cap.Width(), cap.Height(), fps_, kbps, err);
                if (e)
                {
                    Log(L"%s %dx%d up to %d kbit/s - %s", Wide(c).c_str(), cap.Width(), cap.Height(), kbps, e->name.c_str());
                    return e;
                }
                Log(L"%s is not available: %s", Wide(c).c_str(), err.c_str());
            }
            if (!clientCodecs_.empty()) Log(L"no video codec, sending JPEG");
            return nullptr;
        }

        void Sent(uint32_t id) { lastSent_ = id; lastSentAt_ = Now(); }

        void CaptureLoop()
        {
            try { Capture(); }
            catch (const ClosedError&) {}
            catch (const std::exception& e)
            {
                if (stop_) return;
                Log(L"capture: %s", Wide(e.what()).c_str());
                Kick(S::ByeCapture);
            }
            stop_ = true;
            shutdown(sock_, SD_BOTH);
        }

        void Capture()
        {
            ScreenCapturer cap;
            std::unique_ptr<VideoEncoder> enc;
            bool forceKey = false;
            ULONGLONG lastChange = 0, lastFrame = 0, lastEnum = 0, lastCursorAt = 0;
            CursorState lastCursor;
            desktop::Ensure();
            auto monitors = EnumerateMonitors();

            while (!stop_)
            {
                if (desktop::Ensure() && cap.Width()) { cap.Reset(); sendInfo_ = true; }
                ULONGLONG now = Now();
                if (now - lastEnum > 3000)
                {
                    lastEnum = now;
                    auto fresh = EnumerateMonitors();
                    if (fresh != monitors) { monitors = std::move(fresh); reconfigure_ = true; sendInfo_ = true; }
                }
                if (reconfigure_.exchange(false))
                {
                    const auto& mon = monitors[std::min<size_t>(monitor_, monitors.size() - 1)];
                    cap.Configure(mon, maxWidth_);
                    cap.ForceFull();
                    { std::lock_guard l(geoLock_); mon_ = mon; frameW_ = cap.Width(); frameH_ = cap.Height(); }
                    lastCursor = CursorState();
                    enc.reset();
                    enc = CreateEncoder(cap);
                    codec_ = enc ? enc->codec : "jpeg";
                    encoderName_ = enc ? enc->name : L"";
                    forceKey = true;
                    sendInfo_ = true;
                }
                if (sendInfo_.exchange(false)) SendInfo(monitors, cap.Monitor().index);
                if (refresh_.exchange(false)) { cap.ForceFull(); forceKey = true; }

                if (auto cur = cap.Cursor(); !(cur == lastCursor) || now - lastCursorAt > 500)
                {
                    lastCursor = cur;
                    lastCursorAt = now;
                    Send(Writer(msg::Cursor).U16((uint16_t)cur.x).U16((uint16_t)cur.y).U8(cur.shape).U8(cur.visible).b);
                }

                bool flowOk = lastSent_ - lastAcked_ < 2 || now - lastSentAt_ > 4000;
                if (flowOk && now - lastFrame >= 1000u / std::max(1, (int)fps_))
                {
                    lastFrame = now;
                    if (enc)
                    {
                        bool changed;
                        if (cap.Grab(changed))
                        {
                            if (changed) lastChange = now;
                            if (changed || forceKey || now - lastChange < 700)
                            {
                                bool ok = enc->Encode(cap.Bits(), cap.Width() * 4, forceKey, [&](const uint8_t* data, size_t len, bool key) {
                                    bool ex = enc->index != 0;
                                    uint32_t id = lastSent_ + 1;
                                    Writer w(ex ? msg::VideoEx : msg::Video, 11 + len);
                                    w.U32(id).U16((uint16_t)cap.Width()).U16((uint16_t)cap.Height()).U8(key);
                                    if (ex) w.U8((uint8_t)enc->index);
                                    Send(w.Raw(data, len).b);
                                    Sent(id);
                                });
                                forceKey = false;
                                if (!ok)
                                {
                                    Log(L"%s failed, switching to JPEG", Wide(enc->codec).c_str());
                                    enc.reset();
                                    codec_ = "jpeg";
                                    encoderName_.clear();
                                    sendInfo_ = true;
                                    cap.ForceFull();
                                }
                            }
                        }
                    }
                    else
                    {
                        uint32_t id = lastSent_ + 1;
                        Bytes frame = cap.Capture(id, quality_);
                        if (!frame.empty()) { Send(frame); Sent(id); }
                    }
                }
                Sleep(6);
            }
        }

        void ReceiveLoop()
        {
            auto& input = g->input;
            Bytes m;
            while (!stop_ && ch_->Receive(m) && !m.empty())
            {
                heard = GetTickCount64();
                ByteReader r(m, 1);
                switch (m[0])
                {
                case msg::Ping: Send(Writer(msg::Pong).Raw(r.Take(8), 8).b); break;
                case msg::Ack: lastAcked_ = r.U32(); break;
                case msg::Refresh: refresh_ = true; break;
                case msg::Settings:
                {
                    Json j;
                    if (Json::Parse(r.Rest(), j)) ApplySettings(j);
                    break;
                }
                case msg::MouseAbs:
                {
                    double fx = r.U16(), fy = r.U16();
                    std::lock_guard l(geoLock_);
                    double x = mon_.x + (fx + 0.5) * mon_.width / frameW_, y = mon_.y + (fy + 0.5) * mon_.height / frameH_;
                    input.Post([x, y] { InputInjector::MoveTo(x, y); });
                    break;
                }
                case msg::MouseRel:
                {
                    float dx = r.F32(), dy = r.F32();
                    if (!(std::abs(dx) < 1e5f && std::abs(dy) < 1e5f)) break;
                    std::lock_guard l(geoLock_);
                    double k = mon_.width / (double)frameW_;
                    input.Post([&input, x = dx * k, y = dy * k, mon = mon_] { input.MoveBy(x, y, mon); });
                    break;
                }
                case msg::MouseButton: { int b = r.U8(); bool d = r.U8() != 0; input.Post([b, d] { InputInjector::Button(b, d); }); break; }
                case msg::Wheel: { int dy = (int16_t)r.U16(), dx = (int16_t)r.U16(); input.Post([dy, dx] { InputInjector::Wheel(dy, dx); }); break; }
                case msg::Key: { uint16_t vk = r.U16(); bool d = r.U8() != 0; input.Post([vk, d] { InputInjector::Key(vk, d); }); break; }
                case msg::Text: input.Post([t = Wide(r.Rest())] { InputInjector::TypeText(t); }); break;
                case msg::Sas: input.Post([] { InputInjector::SecureAttention(); }); break;
                case msg::FileCancel: { std::lock_guard l(cancelLock_); cancelled_.insert(r.U32()); break; }
                case msg::UploadBegin: { uint32_t id = r.U32(); int64_t size = (int64_t)r.U64(); uploads_.Begin(id, size, r.Rest()); break; }
                case msg::UploadChunk: { uint32_t id = r.U32(); uploads_.Chunk(id, r.p, r.Left()); break; }
                case msg::UploadEnd: { uint32_t id = r.U32(); uploads_.End(id, r.U8() != 0); break; }
                case msg::Power: Power(r.U8()); break;
                }
            }
        }

        void Power(uint8_t action)
        {
            Log(L"power action %d from %s", action, device.c_str());
            if (action == 4)
            {
                g->input.Post([] {
                    DWORD sid;
                    if (!LockWorkStation() && ProcessIdToSessionId(GetCurrentProcessId(), &sid)) WTSDisconnectSession(WTS_CURRENT_SERVER_HANDLE, sid, FALSE);
                });
                return;
            }
            if (action < 1 || action > 3) return;
            Kick(action == 1 ? S::ByeSleep : action == 2 ? S::ByeRestart : S::ByeShutdown);
            std::thread([action] {
                Sleep(700);
                if (action == 1)
                {
                    Handle token;
                    TOKEN_PRIVILEGES tp = { 1 };
                    tp.Privileges[0].Attributes = SE_PRIVILEGE_ENABLED;
                    if (OpenProcessToken(GetCurrentProcess(), TOKEN_ADJUST_PRIVILEGES | TOKEN_QUERY, token.put()) &&
                        LookupPrivilegeValueW(nullptr, SE_SHUTDOWN_NAME, &tp.Privileges[0].Luid))
                        AdjustTokenPrivileges(token.get(), FALSE, &tp, 0, nullptr, nullptr);
                    SetSuspendState(FALSE, FALSE, FALSE);
                }
                else StartDetached(L"\"" + paths::System32(L"shutdown.exe") + (action == 2 ? L"\" /r /t 0 /f" : L"\" /s /t 0 /f"));
            }).detach();
        }
    };

    void Agent::UpdateLock()
    {
        const bool allowed = LockAllowed();
        std::lock_guard l(mutex);
        lockReleaseAt = 0;
        if (!allowed) { lockHeld = false; lock->Set(false); }
        else if (lockHeld) lock->Set(true);
        else if (current) lock->Set(current->lockWanted && !lockSilent);
        else if (lock->Active()) lockReleaseAt = Now() + kLockGraceMs;
    }

    std::wstring Agent::HoldLock(bool on, Lang l)
    {
        if (on && !LockAllowed()) return T(l, S::LockForbidden);
        {
            std::lock_guard g(mutex);
            lockHeld = on;
            if (current) current->SetLockWanted(on);
            if (!on) { lockReleaseAt = 0; lock->Set(false); }
        }
        Log(L"screen lock turned %s by a command from the phone", on ? L"on" : L"off");
        if (!on) return {};
        UpdateLock();
        for (int i = 0; i < 80 && lock->Active() && !lock->Shown(); i++) Sleep(50);
        return lock->Shown() ? std::wstring() : T(l, S::LockFailed, { T(l, S::LockFailedGeneric) });
    }

    std::string Agent::StatusJson()
    {
        const bool allowed = LockAllowed();
        std::lock_guard l(mutex);
        return "{\"host\":" + JsonStr(HostName()) + ",\"version\":" + JsonStr(std::string_view(kVersionA)) + ",\"os\":\"windows\",\"locked\":" +
               (lock->Active() ? "true" : "false") + ",\"lockAllowed\":" + (allowed ? "true" : "false") + "}";
    }

    bool Agent::AllowLock(bool on)
    {
        {
            std::lock_guard l(cfgLock);
            Config next = cfg;
            next.lockAllowed = on;
            if (!next.Save()) return false;
            cfg = next;
        }
        Log(L"screen lock %s in the icon menu", on ? L"allowed" : L"forbidden");
        if (auto s = Current()) s->SetLockWanted(false);
        UpdateLock();
        return true;
    }

    void Agent::LockTimer()
    {
        for (;; Sleep(500))
        {
            const bool cfgAllowed = LockAllowed();
            std::lock_guard l(mutex);
            if (current)
            {
                const bool silent = Now() > current->heard + current->silence;
                if (silent != lockSilent)
                {
                    lockSilent = silent;
                    Log(silent ? L"no answer from the phone" : L"the phone is answering again");
                    if (!lockHeld && cfgAllowed) lock->Set(current->lockWanted && !silent);
                }
            }
            if (lockReleaseAt && Now() >= lockReleaseAt)
            {
                lockReleaseAt = 0;
                if (!current) lock->Set(false);
            }
        }
    }

    void Agent::LockReleased(std::function<std::wstring(Lang)> text)
    {
        { std::lock_guard l(mutex); lockHeld = false; }
        if (auto s = Current()) s->LockReleased(text(s->lang));
    }

    void Agent::Fail(const std::string& ip, const wchar_t* why)
    {
        std::lock_guard l(mutex);
        if (fails.size() > 1000) fails.clear();
        auto& f = fails[ip];
        if (f.count == 0 || Now() - f.first > 10 * 60'000) f = { 0, Now(), 0 };
        if (++f.count >= 5) f.banUntil = Now() + 15 * 60'000;
        Log(L"auth fail from %s: %s (%d)%s", Wide(ip).c_str(), why, f.count, f.count >= 5 ? L", banned for 15 min" : L"");
    }

    SOCKET OpenListener(int port)
    {
        SOCKET ls = WSASocketW(AF_INET6, SOCK_STREAM, IPPROTO_TCP, nullptr, 0, WSA_FLAG_OVERLAPPED | WSA_FLAG_NO_HANDLE_INHERIT);
        DWORD off = 0, on = 1;
        setsockopt(ls, IPPROTO_IPV6, IPV6_V6ONLY, (char*)&off, sizeof(off));
        setsockopt(ls, SOL_SOCKET, SO_EXCLUSIVEADDRUSE, (char*)&on, sizeof(on));
        sockaddr_in6 a = {};
        a.sin6_family = AF_INET6;
        a.sin6_port = htons((u_short)port);
        if (ls != INVALID_SOCKET && !bind(ls, (sockaddr*)&a, sizeof(a)) && !listen(ls, 64)) return ls;
        Log(L"listen %d: %s", port, WinError(WSAGetLastError()).c_str());
        if (ls != INVALID_SOCKET) closesocket(ls);
        return INVALID_SOCKET;
    }

    void Agent::Listen()
    {
        for (;;)
        {
            SOCKET ls;
            {
                std::lock_guard l(listenLock);
                if (listener == INVALID_SOCKET) listener = OpenListener(Port());
                ls = listener;
            }
            if (ls == INVALID_SOCKET) { Sleep(2000); continue; }
            Log(L"listening on %d", Port());
            SOCKET c;
            while ((c = accept(ls, nullptr, nullptr)) != INVALID_SOCKET)
            {
                SetHandleInformation((HANDLE)c, HANDLE_FLAG_INHERIT, 0);
                try { std::thread([this, c] { HandleConnection(c); }).detach(); }
                catch (...) { closesocket(c); }
            }
            const int error = WSAGetLastError();
            {
                std::lock_guard l(listenLock);
                if (listener != ls) continue;
                closesocket(ls);
                listener = INVALID_SOCKET;
            }
            Log(L"accept: %s", WinError(error).c_str());
            Sleep(2000);
        }
    }

    std::string Agent::ChangePort(int port)
    {
        if (port < 1 || port > kMaxPort) return "{\"error\":\"range\"}";
        if (port == Port()) return "{\"ok\":true}";
        {
            std::lock_guard l(listenLock);
            SOCKET next = OpenListener(port);
            if (next == INVALID_SOCKET) return "{\"error\":\"busy\"}";
            bool saved;
            {
                std::lock_guard c(cfgLock);
                Config changed = cfg;
                changed.port = port;
                saved = changed.Save();
                if (saved) cfg = changed;
            }
            if (!saved)
            {
                closesocket(next);
                return "{\"error\":\"save failed\"}";
            }
            SOCKET old = std::exchange(listener, next);
            if (old != INVALID_SOCKET) closesocket(old);
        }
        if (pipeio::TestName(L"").empty()) PublishPort(port);
        Log(L"port changed to %d", port);
        return "{\"ok\":true}";
    }

    std::string PeerIp(SOCKET s)
    {
        sockaddr_in6 a = {};
        int len = sizeof(a);
        char buf[64] = {};
        if (getpeername(s, (sockaddr*)&a, &len)) return {};
        if (IN6_IS_ADDR_V4MAPPED(&a.sin6_addr)) InetNtopA(AF_INET, a.sin6_addr.u.Byte + 12, buf, sizeof(buf));
        else InetNtopA(AF_INET6, &a.sin6_addr, buf, sizeof(buf));
        return buf;
    }

    void Agent::HandleConnection(SOCKET s)
    {
        struct Closer { SOCKET s; ~Closer() { closesocket(s); } } closer{ s };
        std::string ip = PeerIp(s);
        if (ip.empty()) return;
        std::shared_ptr<Session> session;
        {
            struct Slot { std::atomic<int>& n; int v; explicit Slot(std::atomic<int>& c) : n(c), v(++c) {} ~Slot() { n--; } } slot(pending);
            {
                std::lock_guard l(mutex);
                auto f = fails.find(ip);
                if (f != fails.end() && f->second.banUntil > Now()) return;
            }
            if (slot.v > 16) return;

            DWORD on = 1, timeout = 10'000, sendTimeout = 30'000;
            int sendBuf = 1 << 20;
            setsockopt(s, IPPROTO_TCP, TCP_NODELAY, (char*)&on, sizeof(on));
            setsockopt(s, SOL_SOCKET, SO_KEEPALIVE, (char*)&on, sizeof(on));
            setsockopt(s, SOL_SOCKET, SO_SNDBUF, (char*)&sendBuf, sizeof(sendBuf));
            setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, (char*)&timeout, sizeof(timeout));
            setsockopt(s, SOL_SOCKET, SO_SNDTIMEO, (char*)&sendTimeout, sizeof(sendTimeout));
            try
            {
                std::unique_ptr<SecureChannel> ch;
                auto hs = SecureChannel::Accept(s, Code(), ch);
                if (hs == SecureChannel::Handshake::Garbage) { Fail(ip, L"unknown protocol"); return; }
                if (hs == SecureChannel::Handshake::Outdated)
                {
                    Log(L"%s: the code has a different length, or the app on the phone is out of date", Wide(ip).c_str());
                    return;
                }
                if (hs != SecureChannel::Handshake::Ok) return;
                Bytes hello;
                try { if (!ch->Receive(hello)) return; }
                catch (const CryptoError&) { Fail(ip, L"wrong code"); return; }
                auto answer = [&](uint8_t type, const std::string& body) {
                    ch->Send(type, body);
                    shutdown(s, SD_SEND);
                    char rest[256];
                    timeout = 2'000;
                    setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, (char*)&timeout, sizeof(timeout));
                    while (recv(s, rest, sizeof(rest), 0) > 0) {}
                };
                if (!hello.empty() && hello[0] == msg::StatusQuery)
                {
                    { std::lock_guard l(mutex); fails.erase(ip); }
                    answer(msg::Status, StatusJson());
                    return;
                }
                if (hello.empty() || hello[0] != msg::Hello) return;
                Json j;
                Json::Parse({ (const char*)hello.data() + 1, hello.size() - 1 }, j);
                if (std::string cmd = j.Str("command"); cmd == "lock" || cmd == "unlock")
                {
                    { std::lock_guard l(mutex); fails.erase(ip); }
                    Lang l = Lang::En;
                    ParseLang(j.Str("lang"), l);
                    answer(msg::Bye, Utf8(HoldLock(cmd == "lock", l)));
                    return;
                }
                timeout = kReceiveMs;
                setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, (char*)&timeout, sizeof(timeout));
                session = std::make_shared<Session>(s, std::move(ch), ip);
                session->ApplyHello(hello);
            }
            catch (const std::exception& e) { Log(L"conn %s: %s", Wide(ip).c_str(), Wide(e.what()).c_str()); return; }
        }
        std::shared_ptr<Session> old;
        {
            std::lock_guard l(mutex);
            fails.erase(ip);
            old = std::exchange(current, session);
            lockSilent = false;
        }
        if (old) { old->Kick(S::ByeOther); old.reset(); }
        Log(L"client connected: %s from %s, screen lock %s", session->device.c_str(), Wide(ip).c_str(), session->lockWanted ? L"on" : L"off");
        UpdateLock();
        session->onEnd = [this, me = session.get()] {
            {
                std::lock_guard l(mutex);
                if (current.get() != me) return;
                current.reset();
            }
            UpdateLock();
        };
        session->Run();
        Log(L"client disconnected: %s", session->device.c_str());
    }

    void StopOwnService()
    {
        if (!pipeio::TestName(L"").empty()) ExitProcess(0);
        SC_HANDLE scm = OpenSCManagerW(nullptr, nullptr, SC_MANAGER_CONNECT);
        SC_HANDLE service = scm ? OpenServiceW(scm, kServiceName, SERVICE_STOP) : nullptr;
        SERVICE_STATUS st;
        const bool ok = service && ControlService(service, SERVICE_CONTROL_STOP, &st);
        Log(L"quit from the icon menu: %s", ok ? L"ok" : WinError(GetLastError()).c_str());
        if (service) CloseServiceHandle(service);
        if (scm) CloseServiceHandle(scm);
    }

    void Agent::ControlPipe()
    {
        for (;;)
        {
            Handle pipe(pipeio::CreateServer(kPipeName, 1));
            if (!pipe) { Log(L"pipe: %s", WinError(GetLastError()).c_str()); Sleep(1000); continue; }
            if (!ConnectNamedPipe(pipe.get(), nullptr) && GetLastError() != ERROR_PIPE_CONNECTED) continue;
            std::string cmd;
            char c;
            DWORD n;
            for (ULONGLONG end = Now() + 2000; Now() < end && cmd.size() < 256;)
            {
                if (!PeekNamedPipe(pipe.get(), nullptr, 0, nullptr, &n, nullptr)) break;
                if (n == 0) { Sleep(5); continue; }
                if (!ReadFile(pipe.get(), &c, 1, &n, nullptr) || c == '\n') break;
                if (c != '\r') cmd += c;
            }
            if (cmd.starts_with("\xEF\xBB\xBF")) cmd.erase(0, 3);
            std::string reply = Command(cmd) + "\n";
            if (pipeio::WriteAll(pipe.get(), reply.data(), reply.size())) FlushFileBuffers(pipe.get());
            DisconnectNamedPipe(pipe.get());
            if (cmd == "quit") StopOwnService();
        }
    }

    std::string Agent::Command(const std::string& cmd)
    {
        auto s = Current();
        auto code = [&] { std::lock_guard l(cfgLock); return "{\"code\":" + JsonStr(cfg.code) + ",\"port\":" + std::to_string(cfg.port) + "}"; };
        if (cmd == "status")
        {
            std::lock_guard l(mutex);
            return std::string("{\"connected\":") + (s ? "true" : "false") + ",\"device\":" + JsonStr(s ? s->device : L"") +
                   ",\"ip\":" + JsonStr(s ? s->ip : "") + ",\"since\":" + JsonStr(s ? s->since : L"") + ",\"port\":" + std::to_string(Port()) +
                   ",\"version\":" + JsonStr(std::string_view(kVersionA)) + ",\"lockForbidden\":" + (LockAllowed() ? "false" : "true") + ",\"uploads\":" + std::to_string(uploadCount) +
                   ",\"lastUpload\":" + JsonStr(lastUpload) + "}";
        }
        if (cmd == "code") return code();
        if (cmd == "newcode")
        {
            {
                std::lock_guard l(cfgLock);
                Config next = cfg;
                next.code = Config::NewCode();
                if (!next.Save()) return "{\"error\":\"save failed\"}";
                cfg = next;
            }
            if (s) s->Kick(S::ByeCodeChanged);
            Log(L"connection code changed");
            return code();
        }
        if (cmd == "lock on" || cmd == "lock off") return AllowLock(cmd == "lock on") ? "{\"ok\":true}" : "{\"error\":\"save failed\"}";
        if (cmd.starts_with("port ")) return ChangePort(atoi(cmd.c_str() + 5));
        if (cmd == "kick") { if (s) s->Kick(S::ByeKicked); return "{\"ok\":true}"; }
        if (cmd == "quit")
        {
            if (s) s->Kick(S::ByeQuit);
            return "{\"ok\":true}";
        }
        if (cmd == "wol") return "{\"nics\":" + NetworkAdaptersJson() + ",\"host\":" + JsonStr(HostName()) + ",\"port\":" + std::to_string(Port()) + "}";
        if (cmd.starts_with("lang "))
        {
            Lang l;
            if (!ParseLang(cmd.substr(5), l)) return "{\"error\":\"unknown language\"}";
            return SaveUiLang(l) ? "{\"ok\":true}" : "{\"error\":\"save failed\"}";
        }
        return "{\"error\":\"unknown\"}";
    }

    void Agent::FilePipe()
    {
        for (;;)
        {
            HANDLE pipe = pipeio::CreateServer(kFilePipeName, PIPE_UNLIMITED_INSTANCES);
            if (!pipe) { Log(L"file pipe: %s", WinError(GetLastError()).c_str()); Sleep(1000); continue; }
            if (!ConnectNamedPipe(pipe, nullptr) && GetLastError() != ERROR_PIPE_CONNECTED) { CloseHandle(pipe); continue; }
            std::thread([this, pipe] { HandleFile(pipe); CloseHandle(pipe); }).detach();
        }
    }

    void Agent::HandleFile(HANDLE pipe)
    {
        std::string hdr;
        Json j;
        if (!pipeio::ReadBlob(pipe, hdr, 64 * 1024) || !Json::Parse(hdr, j)) return;
        std::string name = j.Str("name", "file");
        int64_t size = (int64_t)j.Num("size", -1);
        if (size < 0) return;
        {
            std::lock_guard one(fileGate);
            auto s = Current();
            if (!s) pipeio::WriteStatus(pipe, 0, T(S::SendNoPhone));
            else
            {
                pipeio::WriteStatus(pipe, 1, L"");
                Log(L"send file to %s: %s (%lld bytes)", s->device.c_str(), Wide(name).c_str(), size);
                std::wstring text;
                uint8_t status = s->SendFile(name, size, pipe, text);
                Log(L"send file %s: status %d %s", Wide(name).c_str(), status, text.c_str());
                pipeio::WriteStatus(pipe, status, text);
            }
        }
        char rest[64 * 1024];
        DWORD n;
        while (ReadFile(pipe, rest, sizeof(rest), &n, nullptr) && n > 0) {}
    }
}

int RunAgent()
{
    timeBeginPeriod(1);
    CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    WSADATA wsa;
    WSAStartup(MAKEWORD(2, 2), &wsa);
    LoadUiLang();
    static Agent agent;
    g = &agent;
    agent.cfg = Config::Load();
    if (!agent.cfg.HasCode())
    {
        agent.cfg.code = Config::NewCode();
        if (!agent.cfg.Save()) Log(L"config save: %s", WinError(GetLastError()).c_str());
    }
    agent.lock = std::make_unique<ScreenLock>([] { return g->Code(); });
    agent.lock->onUnlocked = [] { g->LockReleased([](Lang l) { return T(l, S::LockReleased); }); };
    agent.lock->onFailed = [](std::function<std::wstring(int)> why) {
        g->LockReleased([why](Lang l) { return T(l, S::LockFailed, { why((int)l) }); });
    };
    Log(L"agent %s start, port=%d", kVersion, agent.cfg.port);
    std::thread([] { g->ControlPipe(); }).detach();
    std::thread([] { g->FilePipe(); }).detach();
    std::thread([] { g->LockTimer(); }).detach();
    std::thread(vdd::Watch).detach();
    agent.Listen();
    return 0;
}
