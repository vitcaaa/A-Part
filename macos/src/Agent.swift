import AppKit

final class Agent {
    static let shared = Agent()

    enum Event { case connected(String, String), disconnected, uploaded(String), fileFailed(String, String) }

    var onEvent: ((Event) -> Void)?

    private struct Fails { var count = 0, first = 0.0, bannedUntil = 0.0 }

    private let lock = NSLock()
    private var current: Session?
    private var fails: [String: Fails] = [:]
    private var pending = 0
    private var lockRelease: DispatchWorkItem?
    private var fileSeq: UInt32 = 0
    private let files = DispatchQueue(label: "apart.files", qos: .userInitiated)

    private let lockGrace = 3.0
    private var held = false
    private var silent = false
    private var nextListener: Int32?

    var session: Session? { lock.locked { current } }
    var lockHeld: Bool { lock.locked { held } }

    private func emit(_ e: Event) { DispatchQueue.main.async { self.onEvent?(e) } }

    func start() {
        signal(SIGPIPE, SIG_IGN)
        ScreenLock.shared.onUnlocked = { [weak self] in
            self?.lock.locked { self?.held = false }
            guard let s = self?.session else { return }
            s.lockReleased(T(s.lang.value, .lockReleased))
        }
        ScreenLock.shared.onFailed = { [weak self] in
            self?.lock.locked { self?.held = false }
            guard let s = self?.session else { return }
            s.lockReleased(T(s.lang.value, .lockFailed, T(s.lang.value, .lockNoAccess)))
        }
        log("agent \(kVersion) start, port=\(Config.shared.port), macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
        startThread("apart.listen") { self.listen() }
        startThread("apart.watch") { self.watch() }
    }

    func uploaded(_ name: String) { emit(.uploaded(name)) }

    func kick(_ reason: S = .byeKicked) { session?.kick(reason) }

    func changePort(_ port: Int) -> PortChange {
        guard let ls = Agent.openListener(port) else { return .busy }
        guard Config.shared.changePort(port) else { close(ls); return .failed }
        let unused: Int32? = lock.locked {
            defer { nextListener = ls }
            return nextListener
        }
        if let u = unused { close(u) }
        log("port changed to \(port)")
        return .done
    }

    enum PortChange { case done, busy, failed }

    func changeCode() -> Bool {
        guard Config.shared.changeCode() else { return false }
        session?.kick(.byeCodeChanged)
        log("connection code changed")
        return true
    }

    func send(_ urls: [URL]) {
        for url in urls {
            files.async {
                let name = url.lastPathComponent
                var dir: ObjCBool = false
                var error: String?
                if !FileManager.default.fileExists(atPath: url.path, isDirectory: &dir) { error = T(.sendNotFound) }
                else if dir.boolValue { error = T(.sendFolder) }
                else if let s = self.session {
                    self.fileSeq += 1
                    log("send file to \(s.device): \(name)")
                    error = s.sendFile(url, id: self.fileSeq)
                } else { error = T(.sendNoPhone) }
                log("send file \(name): \(error ?? "ok")")
                if let e = error { self.emit(.fileFailed(name, e)) }
            }
        }
    }

    func updateLock(from s: Session? = nil) {
        let allowed = Config.shared.lockAllowed
        lock.locked {
            if let s = s, s !== current { return }
            lockRelease?.cancel()
            lockRelease = nil
            if !allowed { held = false; ScreenLock.shared.set(false); return }
            if held { ScreenLock.shared.set(true); return }
            if let c = current { ScreenLock.shared.set(c.lockWanted.value && !silent); return }
            guard ScreenLock.shared.wanted.value else { return }
            let work = DispatchWorkItem { [weak self] in
                guard let self = self else { return }
                self.lock.locked {
                    self.lockRelease = nil
                    if self.current == nil && !self.held { ScreenLock.shared.set(false) }
                }
            }
            lockRelease = work
            DispatchQueue.global().asyncAfter(deadline: .now() + lockGrace, execute: work)
        }
    }

    func lockChanged(by s: Session, release: Bool) {
        if release { lock.locked { if s === current { held = false } } }
        updateLock(from: s)
    }

    private func holdLock(_ on: Bool, _ l: Lang) -> String {
        if on && !Config.shared.lockAllowed { return T(l, .lockForbidden) }
        lock.locked {
            held = on
            current?.setLockWanted(on)
        }
        log("screen lock turned \(on ? "on" : "off") by a command from the phone")
        guard on else {
            lock.locked { if !held { ScreenLock.shared.set(false) } }
            return ""
        }
        updateLock()
        for _ in 0..<80 where !ScreenLock.shared.shown.value && lockHeld { Thread.sleep(forTimeInterval: 0.05) }
        return ScreenLock.shared.shown.value ? "" : T(l, .lockFailed, T(l, .lockNoAccess))
    }

    private func status() -> [String: Any] {
        ["host": hostName(), "version": kVersion, "os": "macos", "locked": ScreenLock.shared.shown.value, "lockAllowed": Config.shared.lockAllowed]
    }

    func allowLock(_ on: Bool) {
        Config.shared.allowLock(on)
        log("screen lock \(on ? "allowed" : "forbidden") in the icon menu")
        session?.setLockWanted(false)
        updateLock()
    }

    private func watch() {
        while true {
            Thread.sleep(forTimeInterval: 1)
            if let s = session {
                let quiet = now() - s.heard.value > s.silence
                let changed: Bool = lock.locked {
                    guard s === current, silent != quiet else { return false }
                    silent = quiet
                    return true
                }
                if changed {
                    log(quiet ? "no answer from the phone" : "the phone is answering again")
                    updateLock(from: s)
                }
            } else {
                let forgotten: Bool = lock.locked { current == nil && !held && lockRelease == nil && ScreenLock.shared.wanted.value }
                if forgotten { updateLock() }
            }
            ScreenLock.shared.sync()
        }
    }

    private func ended(_ s: Session) {
        let last: Bool = lock.locked {
            guard current === s else { return false }
            current = nil
            return true
        }
        if last { updateLock(); emit(.disconnected) }
    }

    private func fail(_ ip: String, _ why: String) {
        lock.locked {
            if fails.count > 1000 { fails.removeAll() }
            var f = fails[ip] ?? Fails()
            if f.count == 0 || now() - f.first > 600 { f = Fails(count: 0, first: now()) }
            f.count += 1
            if f.count >= 5 { f.bannedUntil = now() + 900 }
            fails[ip] = f
            log("auth fail from \(ip): \(why) (\(f.count))\(f.count >= 5 ? ", banned for 15 min" : "")")
        }
    }

    private static func openListener(_ port: Int) -> Int32? {
        let ls = socket(AF_INET6, SOCK_STREAM, 0)
        guard ls >= 0 else { log("socket: \(String(cString: strerror(errno)))"); return nil }
        var off: Int32 = 0, on: Int32 = 1
        setsockopt(ls, IPPROTO_IPV6, IPV6_V6ONLY, &off, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(ls, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(ls, F_SETFD, FD_CLOEXEC)
        _ = fcntl(ls, F_SETFL, O_NONBLOCK)
        var a = sockaddr_in6()
        a.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        a.sin6_family = sa_family_t(AF_INET6)
        a.sin6_port = in_port_t(UInt16(port)).bigEndian
        let bound = withUnsafePointer(to: &a) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(ls, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) }
        }
        if bound == 0 && Darwin.listen(ls, 64) == 0 { return ls }
        log("listen \(port): \(String(cString: strerror(errno)))")
        close(ls)
        return nil
    }

    private func listen() {
        while true {
            let ready: Int32? = lock.locked {
                defer { nextListener = nil }
                return nextListener
            }
            guard let ls = ready ?? Agent.openListener(Config.shared.port) else {
                Thread.sleep(forTimeInterval: 2)
                continue
            }
            log("listening on \(Config.shared.port)")
            let failed = serve(ls)
            close(ls)
            if failed { Thread.sleep(forTimeInterval: 2) }
        }
    }

    private func serve(_ ls: Int32) -> Bool {
        while true {
            var p = pollfd(fd: ls, events: Int16(POLLIN), revents: 0)
            let n = poll(&p, 1, 500)
            if lock.locked({ nextListener != nil }) { return false }
            if n == 0 || (n < 0 && errno == EINTR) { continue }
            let c = n < 0 ? -1 : accept(ls, nil, nil)
            if c < 0 {
                if [EINTR, ECONNABORTED, EAGAIN].contains(errno) { continue }
                log("accept: \(String(cString: strerror(errno)))")
                return true
            }
            _ = fcntl(c, F_SETFD, FD_CLOEXEC)
            _ = fcntl(c, F_SETFL, 0)
            startThread("apart.session") { self.handle(c) }
        }
    }

    private static func peer(_ fd: Int32) -> String? {
        var a = sockaddr_in6(), len = socklen_t(MemoryLayout<sockaddr_in6>.size)
        let ok = withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getpeername(fd, $0, &len) == 0 } }
        var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        guard ok, inet_ntop(AF_INET6, &a.sin6_addr, &buf, socklen_t(buf.count)) != nil else { return nil }
        let s = String(cString: buf)
        return s.hasPrefix("::ffff:") && s.contains(".") ? String(s.dropFirst(7)) : s
    }

    private func handle(_ fd: Int32) {
        guard let ip = Agent.peer(fd), let s = admit(fd, ip) else { close(fd); return }
        let old: Session? = lock.locked {
            fails[ip] = nil
            silent = false
            defer { current = s }
            return current
        }
        old?.kick(.byeOther)
        log("client connected: \(s.device) from \(ip), screen lock \(s.lockWanted.value ? "on" : "off")")
        updateLock()
        emit(.connected(s.device, ip))
        s.onEnd = { [weak self, weak s] in if let s = s { self?.ended(s) } }
        s.heard.value = now()
        s.run()
        log("client disconnected: \(s.device)")
    }

    private func admit(_ fd: Int32, _ ip: String) -> Session? {
        let allowed: Bool = lock.locked {
            pending += 1
            return pending <= 16 && (fails[ip]?.bannedUntil ?? 0) <= now()
        }
        defer { lock.locked { pending -= 1 } }
        guard allowed else { return nil }

        func option(_ level: Int32, _ name: Int32, _ value: Int32) {
            var v = value
            setsockopt(fd, level, name, &v, socklen_t(MemoryLayout<Int32>.size))
        }
        func timeout(_ name: Int32, _ seconds: Int) {
            var t = timeval(tv_sec: seconds, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, name, &t, socklen_t(MemoryLayout<timeval>.size))
        }
        option(IPPROTO_TCP, TCP_NODELAY, 1)
        option(SOL_SOCKET, SO_KEEPALIVE, 1)
        option(SOL_SOCKET, SO_NOSIGPIPE, 1)
        option(SOL_SOCKET, SO_SNDBUF, 1 << 20)
        timeout(SO_RCVTIMEO, 10)
        timeout(SO_SNDTIMEO, 30)
        do {
            switch try SecureChannel.accept(fd, code: Config.shared.normalizedCode) {
            case .gone: return nil
            case .garbage: fail(ip, "unknown protocol"); return nil
            case .outdated:
                log("\(ip): the code has a different length, or the app on the phone is out of date")
                return nil
            case .ok(let ch):
                let hello: Data?
                do { hello = try ch.receive() } catch { fail(ip, "wrong code"); return nil }
                func answer(_ m: Data) throws {
                    try ch.send(m)
                    _ = Darwin.shutdown(fd, SHUT_WR)
                    timeout(SO_RCVTIMEO, 2)
                    var rest = [UInt8](repeating: 0, count: 256)
                    while Darwin.recv(fd, &rest, rest.count, 0) > 0 {}
                }
                if hello?.first == Msg.statusQuery {
                    lock.locked { fails[ip] = nil }
                    try answer(Writer(Msg.status).raw(try JSONSerialization.data(withJSONObject: status())).data)
                    return nil
                }
                guard let h = hello, h.first == Msg.hello else { return nil }
                let j = ((try? JSONSerialization.jsonObject(with: Data(h.dropFirst()))) as? [String: Any]) ?? [:]
                if let c = j["command"] as? String, c == "lock" || c == "unlock" {
                    lock.locked { fails[ip] = nil }
                    try answer(Writer(Msg.bye).str(holdLock(c == "lock", Lang(rawValue: j["lang"] as? String ?? "") ?? .en)).data)
                    return nil
                }
                timeout(SO_RCVTIMEO, 15)
                return Session(ch, ip: ip, hello: h)
            }
        } catch { return nil }
    }
}
