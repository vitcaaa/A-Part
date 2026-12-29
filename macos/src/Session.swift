import AppKit
import IOKit.pwr_mgt

final class Session {
    let ip: String
    let since: String
    private(set) var device = ""
    let lockWanted = Atomic(true)
    let lang = Atomic(Lang.en)

    private struct Settings { var maxWidth = 1920, quality = 65, fps = 30, monitor = 0, bitrate = 0, codec = "h264" }

    let heard = Atomic(now())
    private(set) var silence = 12.0
    var onEnd: (() -> Void)?

    private let channel: SecureChannel
    private let stop = Atomic(false)
    private let settings = Atomic(Settings())
    private let reconfigure = Atomic(true), refresh = Atomic(false), sendInfo = Atomic(true)
    private let lastAcked = Atomic<UInt32>(0)
    private let geometry = Atomic<(bounds: CGRect, width: Int, height: Int)>((CGRect(x: 0, y: 0, width: 1, height: 1), 1, 1))
    private let cancelled = Atomic(Set<UInt32>())
    private var clientCodecs = Set<String>()
    private var uploads: UploadReceiver!

    private var lastSent: UInt32 = 0, lastSentAt = 0.0
    private var codec = "jpeg", encoderName = ""

    init(_ channel: SecureChannel, ip: String, hello: Data) {
        self.channel = channel
        self.ip = ip
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm"
        since = f.string(from: Date())
        uploads = UploadReceiver(result: { [weak self] id, ok, text in try? self?.channel.send(Writer(Msg.uploadResult).u32(id).u8(ok ? 1 : 0).str(text).data) },
                                 saved: { name in Agent.shared.uploaded(name) })
        let j = Session.json(hello)
        if let l = Lang(rawValue: j["lang"] as? String ?? "") { lang.value = l }
        uploads.lang = lang.value
        device = String((j["device"] as? String ?? "").prefix(40))
        if device.isEmpty { device = T(.phoneDefaultName) }
        clientCodecs = Set(j["codecs"] as? [String] ?? [])
        if (j["ping"] as? Int ?? 0) > 0 { silence = 5 }
        apply(j, hello: true)
        if Agent.shared.lockHeld { lockWanted.value = true }
    }

    private static func json(_ message: Data) -> [String: Any] {
        ((try? JSONSerialization.jsonObject(with: Data(message.dropFirst()))) as? [String: Any]) ?? [:]
    }

    func run() {
        var awake: IOPMAssertionID = 0, wake: IOPMAssertionID = 0
        IOPMAssertionDeclareUserActivity("A/Part session" as CFString, kIOPMUserActiveRemote, &wake)
        IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                    "A/Part session" as CFString, &awake)
        let done = DispatchSemaphore(value: 0)
        startThread("apart.capture") { self.captureLoop(); done.signal() }
        do { try receiveLoop() }
        catch is ClosedError {}
        catch { log("session: \(error)") }
        stop.value = true
        channel.shutdown()
        onEnd?()
        InputInjector.shared.post { $0.releaseAll() }
        IOPMAssertionRelease(awake)
        IOPMAssertionRelease(wake)
        uploads.cleanUp()
        done.wait()
        channel.close()
    }

    func kick(_ reason: S) {
        try? channel.send(Msg.bye, T(lang.value, reason))
        stop.value = true
        channel.shutdown()
    }

    func setLockWanted(_ on: Bool) {
        lockWanted.value = on
        sendInfo.value = true
    }

    func notice(_ text: String) { try? channel.send(Msg.notice, text) }

    func lockReleased(_ text: String) {
        lockWanted.value = false
        sendInfo.value = true
        notice(text)
    }

    func sendFile(_ url: URL, id: UInt32) -> String? {
        let handle: FileHandle, size: Int64
        do {
            handle = try FileHandle(forReadingFrom: url)
            size = Int64(try handle.seekToEnd())
            try handle.seek(toOffset: 0)
        } catch { return T(.sendCantOpen, error.localizedDescription) }
        defer { try? handle.close() }
        do {
            func end(_ ok: Bool) throws { try channel.send(Writer(Msg.fileEnd).u32(id).u8(ok ? 1 : 0).data) }
            try channel.send(Writer(Msg.fileBegin).u32(id).u64(UInt64(size)).str(url.lastPathComponent).data)
            var left = size
            while left > 0 {
                if stop.value { return T(.sendPhoneGone) }
                if cancelled.value.contains(id) { try end(false); return T(.sendCancelled) }
                let part = try autoreleasepool { try? handle.read(upToCount: Int(min(left, 256 * 1024))) }
                guard let p = part, !p.isEmpty else { try end(false); return T(.sendIncomplete) }
                try channel.send(Writer(Msg.fileChunk, reserve: p.count + 5).u32(id).raw(p).data)
                left -= Int64(p.count)
            }
            try end(true)
            return nil
        } catch { return T(.sendPhoneGone) }
    }

    private func apply(_ j: [String: Any], hello: Bool = false) {
        var s = settings.value
        func num(_ name: String, _ lo: Int, _ hi: Int) -> Int? { (j[name] as? NSNumber).map { min(max(Int(max(-1e9, min(1e9, $0.doubleValue))), lo), hi) } }
        if let w = num("maxWidth", 0, 7680) { s.maxWidth = w == 0 ? 0 : max(640, w) }
        s.quality = num("quality", 20, 95) ?? s.quality
        s.fps = num("fps", 5, 60) ?? s.fps
        s.monitor = num("monitor", 0, 64) ?? s.monitor
        s.bitrate = num("bitrate", 500, 80_000) ?? s.bitrate
        if let c = j["codec"] as? String, ["h264", "hevc", "av1"].contains(c) { s.codec = c }
        settings.value = s
        if let asked = j["screenLock"] as? Bool {
            let on = asked && Config.shared.lockAllowed
            if asked && !on && !hello { notice(T(lang.value, .lockForbidden)) }
            let changed = lockWanted.exchange(on) != on
            if !hello {
                if changed { log("screen lock turned \(on ? "on" : "off") from the phone") }
                Agent.shared.lockChanged(by: self, release: !on && j["closing"] as? Bool != true)
            }
            sendInfo.value = true
        }
        if j.keys.contains(where: { $0 != "screenLock" && $0 != "closing" }) { reconfigure.value = true }
    }

    private func receiveLoop() throws {
        let input = InputInjector.shared
        while !stop.value {
            let more: Bool = try autoreleasepool {
                guard let m = try channel.receive(), let type = m.first else { return false }
                heard.value = now()
                var r = Reader(m, at: 1)
                switch type {
                case Msg.ping: try channel.send(Writer(Msg.pong).raw(try r.take(8)).data)
                case Msg.ack: lastAcked.value = try r.u32()
                case Msg.refresh: refresh.value = true
                case Msg.settings: apply(Session.json(m))
                case Msg.mouseAbs:
                    let x = Double(try r.u16()), y = Double(try r.u16()), g = geometry.value
                    let p = CGPoint(x: g.bounds.minX + min((x + 0.5) / Double(g.width), 0.9999) * g.bounds.width,
                                    y: g.bounds.minY + min((y + 0.5) / Double(g.height), 0.9999) * g.bounds.height)
                    input.post { $0.move(to: p) }
                case Msg.mouseRel:
                    let dx = try r.f32(), dy = try r.f32(), g = geometry.value
                    guard abs(dx) < 1e5, abs(dy) < 1e5 else { break }
                    let k = g.bounds.width / Double(g.width)
                    input.post { $0.move(dx: Double(dx) * k, dy: Double(dy) * k, in: g.bounds) }
                case Msg.mouseButton:
                    let b = Int(try r.u8()), down = try r.u8() != 0
                    input.post { $0.button(b, down: down) }
                case Msg.wheel:
                    let dy = try r.i16(), dx = try r.i16()
                    input.post { $0.wheel(dy: dy, dx: dx) }
                case Msg.key:
                    let vk = try r.u16(), down = try r.u8() != 0
                    input.post { $0.key(vk: vk, down: down) }
                case Msg.text:
                    let t = r.text()
                    input.post { $0.type(t) }
                case Msg.sas: input.post { $0.forceQuitWindow() }
                case Msg.fileCancel:
                    let id = try r.u32()
                    cancelled.value = [id]
                case Msg.uploadBegin:
                    let id = try r.u32(), size = Int64(bitPattern: try r.u64())
                    uploads.begin(id, size: size, name: r.text())
                case Msg.uploadChunk: uploads.chunk(try r.u32(), r.rest())
                case Msg.uploadEnd: uploads.end(try r.u32(), ok: try r.u8() != 0)
                case Msg.power: power(try r.u8())
                default: break
                }
                return true
            }
            if !more { return }
        }
    }

    private func power(_ action: UInt8) {
        log("power action \(action) from \(device)")
        switch action {
        case 4: InputInjector.shared.post { $0.lockMac() }
        case 1:
            kick(.byeSleep)
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.7) {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
                p.arguments = ["sleepnow"]
                do { try p.run() } catch { log("pmset: \(error.localizedDescription)") }
            }
        case 2, 3:
            DispatchQueue.main.async {
                var error: NSDictionary?
                NSAppleScript(source: "tell application \"System Events\" to \(action == 2 ? "restart" : "shut down")")?.executeAndReturnError(&error)
                if let e = error {
                    log("power: \(e)")
                    self.notice(T(self.lang.value, .powerDenied))
                } else { self.kick(action == 2 ? .byeRestart : .byeShutdown) }
            }
        default: break
        }
    }

    private func captureLoop() {
        do { try capture() }
        catch is ClosedError {}
        catch is NoPermissionError {
            log("screen recording is not allowed")
            kick(.byeNoPermission)
            DispatchQueue.main.async { Permissions.show() }
        } catch {
            if !stop.value { log("capture: \(error)"); kick(.byeCapture) }
        }
        stop.value = true
        channel.shutdown()
    }

    private func info(_ displays: [Display], current: Int) throws {
        let j: [String: Any] = [
            "host": hostName(), "version": kVersion, "os": "macos",
            "monitors": displays.enumerated().map { i, d in ["index": i, "width": d.width, "height": d.height, "primary": d.primary, "name": d.name] as [String: Any] },
            "monitor": current, "nics": networkAdapters().map(\.json), "desktop": "Default",
            "codec": codec, "encoder": encoderName, "encoders": VideoEncoder.available, "screenLock": lockWanted.value,
            "lockAllowed": Config.shared.lockAllowed,
        ]
        try channel.send(Writer(Msg.info).raw(try JSONSerialization.data(withJSONObject: j)).data)
    }

    private func createEncoder(_ s: Settings, width: Int, height: Int) -> VideoEncoder? {
        let kbps = s.bitrate > 0 ? s.bitrate : width <= 1280 ? 2500 : width <= 1920 ? 6000 : width <= 2560 ? 12000 : 20000
        for c in Array(NSOrderedSet(array: [s.codec, "h264"])) as! [String] where clientCodecs.contains(c) && VideoEncoder.available.contains(c) {
            do {
                let e = try VideoEncoder(c, width: width, height: height, fps: s.fps, kbps: kbps)
                log("\(c) \(width)x\(height) up to \(kbps) kbit/s - \(e.name)")
                return e
            } catch { log("\(c) is not available: \(error)") }
        }
        return nil
    }

    private func capture() throws {
        let screen = ScreenCapturer(), tiles = JpegTiles(), cursor = CursorShape()
        var encoder: VideoEncoder?, videoFailed = clientCodecs.isEmpty
        var displays = Display.all(), lastEnum = now(), lastFrame = 0.0, lastChange = 0.0, restarts = 0
        var lastCursor = CursorState(), lastCursorAt = 0.0, forceKey = false, current = 0
        cursor.start()
        defer { screen.stop(); cursor.stop() }

        while !stop.value {
            try autoreleasepool {
                let t = now(), s = settings.value
                if t - lastEnum > 2 {
                    lastEnum = t
                    let f = Display.all()
                    if f != displays { displays = f; reconfigure.value = true }
                }
                if screen.broken.value {
                    restarts += 1
                    if restarts > 20 { throw TextError("the capture keeps stopping") }
                    Thread.sleep(forTimeInterval: 0.5)
                    displays = Display.all()
                    reconfigure.value = true
                }
                if displays.isEmpty { Thread.sleep(forTimeInterval: 0.3); return }
                if reconfigure.exchange(false) {
                    current = min(s.monitor, displays.count - 1)
                    let d = displays[current]
                    encoder = nil
                    try screen.configure(d, maxWidth: s.maxWidth, fps: s.fps, bgra: videoFailed)
                    if !videoFailed {
                        encoder = createEncoder(s, width: screen.width, height: screen.height)
                        if encoder == nil {
                            log("no video codec, sending JPEG")
                            videoFailed = true
                            try screen.configure(d, maxWidth: s.maxWidth, fps: s.fps, bgra: true)
                        }
                    }
                    geometry.value = (d.bounds, screen.width, screen.height)
                    codec = encoder?.codec ?? "jpeg"
                    encoderName = encoder?.name ?? ""
                    tiles.reset()
                    lastCursor = CursorState()
                    forceKey = true
                    sendInfo.value = true
                }
                screen.refreshFilter()
                if sendInfo.exchange(false) { try info(displays, current: current) }
                if refresh.exchange(false) { forceKey = true; tiles.reset() }

                let c = cursor.state(on: displays[current], frameWidth: screen.width, frameHeight: screen.height)
                if c != lastCursor || t - lastCursorAt > 0.5 {
                    lastCursor = c
                    lastCursorAt = t
                    try channel.send(Writer(Msg.cursor).u16(c.x).u16(c.y).u8(c.shape).u8(c.visible ? 1 : 0).data)
                }

                let flowing = lastSent &- lastAcked.value < 2 || t - lastSentAt > 4
                if flowing && t - lastFrame >= 1 / Double(s.fps) - 0.002, let g = screen.grab() {
                    lastFrame = t
                    if g.changed { lastChange = t }
                    if let e = encoder {
                        if g.changed || forceKey || t - lastChange < 0.7 {
                            if let units = e.encode(g.image, forceKey: forceKey) {
                                if !units.isEmpty { forceKey = false }
                                for u in units { try sendVideo(u.data, key: u.key, encoder: e, width: screen.width, height: screen.height) }
                            } else {
                                log("\(e.codec) failed, switching to JPEG")
                                videoFailed = true
                                reconfigure.value = true
                            }
                        }
                    } else if g.changed || forceKey, let m = tiles.message(g.image, id: lastSent + 1, quality: s.quality) {
                        forceKey = false
                        try channel.send(m)
                        sent()
                    }
                }
            }
            Thread.sleep(forTimeInterval: 0.004)
        }
    }

    private func sent() { lastSent += 1; lastSentAt = now() }

    private func sendVideo(_ data: Data, key: Bool, encoder: VideoEncoder, width: Int, height: Int) throws {
        let ex = encoder.index != 0
        var w = Writer(ex ? Msg.videoEx : Msg.video, reserve: data.count + 12).u32(lastSent + 1).u16(width).u16(height).u8(key ? 1 : 0)
        if ex { w = w.u8(encoder.index) }
        try channel.send(w.raw(data).data)
        sent()
    }
}
