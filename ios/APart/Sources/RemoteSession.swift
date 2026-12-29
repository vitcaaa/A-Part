import SwiftUI
import UIKit

@MainActor
final class RemoteSession: ObservableObject, Identifiable {
    enum Phase: Equatable {
        case connecting
        case connected
        case closed(String)
    }

    let id = UUID()
    @Published var phase: Phase = .connecting
    @Published var info: ServerInfo?
    @Published var notice: String?
    @Published var transfers: [Transfer] = []

    let stats = SessionStats()

    struct Transfer: Identifiable, Equatable {
        enum State: Equatable { case active, done, failed(String) }
        let upload: Bool
        let fileId: UInt32
        let name: String
        let size: Int64
        var moved: Int64 = 0
        var state: State = .active
        var savedURL: URL?
        var savedName: String?
        var id: String { (upload ? "u" : "d") + String(fileId) }
        var progress: Double { size > 0 ? min(1, Double(moved) / Double(size)) : 1 }
    }

    private func updateTransfer(upload: Bool, _ id: UInt32, _ change: (inout Transfer) -> Void) {
        if let i = transfers.firstIndex(where: { $0.upload == upload && $0.fileId == id }) { change(&transfers[i]) }
    }

    weak var canvas: RemoteCanvasView?

    let computer: Computer
    private let store: Store
    private var conn: RemoteConnection?
    private var frameCount = 0
    private var fpsTimer: Timer?

    @Published var screenLock: Bool

    init(store: Store, computer: Computer) {
        self.store = store
        self.computer = computer
        screenLock = store.screenLockDefault
    }

    var isConnected: Bool { phase == .connected }
    var screenLockSupported: Bool { info?.screenLock != nil }
    var desktopIsSecure: Bool { (info?.desktop ?? "Default").lowercased() != "default" }

    func connect() {
        if Store.isDemo { loadDemo(); return }
        conn?.stop()
        phase = .connecting
        info = nil
        let c = RemoteConnection(computer, hello: [
            "device": UIDevice.current.name,
            "maxWidth": store.quality.maxWidth,
            "quality": store.quality.jpeg,
            "fps": store.fps,
            "bitrate": store.quality.bitrate,
            "codec": store.videoCodec.rawValue,
            "codecs": VideoCodec.deviceSupported.map(\.rawValue) + ["jpeg"],
            "screenLock": screenLock,
            "ping": 1,
            "lang": store.language.rawValue,
        ])
        c.onEvent = { [weak self] e in MainActor.assumeIsolated { self?.handle(e) } }
        conn = c
        c.start()
        fpsTimer?.invalidate()
        fpsTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.stats.fps = self.frameCount
                self.frameCount = 0
            }
        }
    }

    func disconnect() {
        fpsTimer?.invalidate()
        if isConnected && screenLock && screenLockSupported {
            conn?.sendJSONAndStop(Msg.settings, ["screenLock": false, "closing": true])
        } else {
            conn?.stop()
        }
        conn = nil
        if case .closed = phase {} else { phase = .closed(L(.disconnected)) }
    }

    private func handle(_ e: RemoteConnection.Event) {
        switch e {
        case .info(let i, let first):
            info = i
            computer.remember(i)
            if let l = i.screenLock, l != screenLock { screenLock = l }
            if first {
                phase = .connected
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            }
        case .frame(let img):
            frameCount += 1
            canvas?.setFrame(img)
        case .video(let sample, let w, let h):
            frameCount += 1
            canvas?.setVideo(sample, width: w, height: h)
        case .cursor(let x, let y, let shape, let visible):
            canvas?.setRemoteCursor(x: x, y: y, shape: shape, visible: visible)
        case .pong(let ms):
            stats.rtt = ms
        case .notice(let s):
            notice = s
        case .fileStarted(let id, let name, let size):
            transfers.append(Transfer(upload: false, fileId: id, name: name, size: size))
        case .fileProgress(let id, let received):
            updateTransfer(upload: false, id) { $0.moved = received }
        case .fileDone(let id, let url):
            updateTransfer(upload: false, id) { $0.moved = $0.size; $0.state = .done; $0.savedURL = url }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        case .fileFailed(let id, let reason):
            updateTransfer(upload: false, id) { $0.state = .failed(reason) }
        case .uploadStarted(let id, let name, let size):
            transfers.append(Transfer(upload: true, fileId: id, name: name, size: size))
        case .uploadProgress(let id, let sent):
            updateTransfer(upload: true, id) { $0.moved = sent }
        case .uploadDone(let id, let savedAs):
            updateTransfer(upload: true, id) { $0.moved = $0.size; $0.state = .done; $0.savedName = savedAs }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        case .uploadFailed(let id, let reason):
            updateTransfer(upload: true, id) { $0.state = .failed(reason) }
        case .closed(let reason):
            fpsTimer?.invalidate()
            conn = nil
            phase = .closed(reason)
        }
    }

    func applyQuality() {
        conn?.sendJSON(Msg.settings, ["maxWidth": store.quality.maxWidth, "quality": store.quality.jpeg,
                                      "fps": store.fps, "bitrate": store.quality.bitrate,
                                      "codec": store.videoCodec.rawValue])
    }

    func selectMonitor(_ index: Int) {
        conn?.sendJSON(Msg.settings, ["monitor": index])
    }

    func setScreenLock(_ on: Bool) {
        guard screenLockSupported else { notice = L(.mLockOutdated); return }
        screenLock = on
        conn?.sendJSON(Msg.settings, ["screenLock": on])
    }

    func refresh() { conn?.send(Msg.refresh) }

    func cancelTransfer(_ t: Transfer) {
        if t.upload { conn?.cancelUpload(t.fileId) } else { conn?.cancelFileTransfer(t.fileId) }
    }

    func dismissTransfer(_ t: Transfer) { transfers.removeAll { $0.id == t.id } }

    private func loadDemo() {
        phase = .connected
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Report.zip")
        try? Data("demo".utf8).write(to: url)
        var done = Transfer(upload: false, fileId: 1, name: "Report.zip", size: 48_000_000)
        done.moved = done.size; done.state = .done; done.savedURL = url
        var up = Transfer(upload: true, fileId: 2, name: "IMG_0412.HEIC", size: 3_100_000)
        up.moved = up.size; up.state = .done; up.savedName = "IMG_0412.HEIC"
        var active = Transfer(upload: false, fileId: 3, name: "Presentation.mp4", size: 900_000_000)
        active.moved = 312_000_000
        transfers = [done, up, active]
    }

    func upload(url: URL, scoped: Bool, deleteAfter: Bool) {
        guard let conn else {
            if scoped { url.stopAccessingSecurityScopedResource() }
            if deleteAfter { try? FileManager.default.removeItem(at: url) }
            return
        }
        conn.upload(url: url, scoped: scoped, deleteAfter: deleteAfter)
    }

    func moveRelative(dx: CGFloat, dy: CGFloat) {
        var d = Data(); d.beF32(Float(dx)); d.beF32(Float(dy))
        conn?.send(Msg.mouseRel, d)
    }

    func moveAbsolute(x: CGFloat, y: CGFloat) {
        var d = Data()
        d.be16(UInt16(clamping: Int(x.rounded(.down))))
        d.be16(UInt16(clamping: Int(y.rounded(.down))))
        conn?.send(Msg.mouseAbs, d)
    }

    enum Button: UInt8 { case left = 0, right = 1, middle = 2 }

    func button(_ b: Button, down: Bool) {
        conn?.send(Msg.mouseButton, Data([b.rawValue, down ? 1 : 0]))
    }

    func click(_ b: Button = .left) {
        button(b, down: true)
        button(b, down: false)
    }

    func wheel(dy: Int, dx: Int = 0) {
        guard dy != 0 || dx != 0 else { return }
        var d = Data()
        d.be16(UInt16(bitPattern: Int16(clamping: dy)))
        d.be16(UInt16(bitPattern: Int16(clamping: dx)))
        conn?.send(Msg.wheel, d)
    }

    func key(_ vk: UInt16, down: Bool) {
        var d = Data(); d.be16(vk); d.append(down ? 1 : 0)
        conn?.send(Msg.key, d)
    }

    func tap(_ vk: UInt16) {
        key(vk, down: true)
        key(vk, down: false)
    }

    func combo(_ mods: [UInt16], _ vk: UInt16) {
        mods.forEach { key($0, down: true) }
        tap(vk)
        mods.reversed().forEach { key($0, down: false) }
    }

    @Published var stickyMods: [UInt16] = []

    func toggleMod(_ vk: UInt16) {
        if let i = stickyMods.firstIndex(of: vk) {
            stickyMods.remove(at: i)
            key(vk, down: false)
        } else {
            stickyMods.append(vk)
            key(vk, down: true)
        }
    }

    func releaseMods() {
        for m in stickyMods.reversed() { key(m, down: false) }
        stickyMods = []
    }

    func press(_ vk: UInt16) {
        tap(vk)
        if !stickyMods.isEmpty { releaseMods() }
    }

    func typeFromKeyboard(_ s: String) {
        if !stickyMods.isEmpty, s.count == 1, let c = s.first, let vk = VK.forChar(c) {
            press(vk)
            return
        }
        if s == "\n" { press(VK.enter); return }
        text(s)
        if !stickyMods.isEmpty { releaseMods() }
    }

    func text(_ s: String) {
        guard !s.isEmpty else { return }
        conn?.send(Msg.text, Data(s.utf8))
    }

    func ctrlAltDel() { conn?.send(Msg.sas) }

    enum Power: UInt8 { case sleep = 1, restart = 2, shutdown = 3, lock = 4 }

    func power(_ p: Power) { conn?.send(Msg.power, Data([p.rawValue])) }
}

enum PowerCommand {
    @MainActor
    static func send(_ action: RemoteSession.Power, store: Store, computer: Computer) async -> String? {
        await withCheckedContinuation { (cont: CheckedContinuation<String?, Never>) in
            let c = RemoteConnection(computer, hello: [
                "device": UIDevice.current.name,
                "maxWidth": 640,
                "quality": 20,
                "fps": 5,
                "screenLock": false,
                "ping": 1,
                "lang": store.language.rawValue,
            ])
            var done = false
            var sent = false
            func finish(_ result: String?) {
                guard !done else { return }
                done = true
                c.onEvent = nil
                c.stop()
                cont.resume(returning: result)
            }
            c.onEvent = { e in MainActor.assumeIsolated {
                switch e {
                case .info(let info, let first):
                    guard first else { return }
                    computer.remember(info)
                    c.send(Msg.power, Data([action.rawValue]))
                    sent = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { MainActor.assumeIsolated { finish(nil) } }
                case .closed(let reason):
                    finish(sent ? nil : reason)
                default:
                    break
                }
            } }
            c.start()
        }
    }
}

enum LockCommand {
    @MainActor
    static func send(_ on: Bool, store: Store, computer: Computer) async -> String? {
        await withCheckedContinuation { (cont: CheckedContinuation<String?, Never>) in
            let c = RemoteConnection(computer, hello: [
                "device": UIDevice.current.name,
                "screenLock": false,
                "command": on ? "lock" : "unlock",
                "lang": store.language.rawValue,
            ])
            var done = false
            func finish(_ result: String?) {
                guard !done else { return }
                done = true
                c.onEvent = nil
                c.stop()
                cont.resume(returning: result)
            }
            c.onEvent = { e in MainActor.assumeIsolated {
                switch e {
                case .info: finish(L(.mLockOutdated))
                case .closed(let reason): finish(reason.isEmpty ? nil : reason)
                default: break
                }
            } }
            c.start()
        }
    }
}

@MainActor
final class SessionStats: ObservableObject {
    @Published var rtt: Int?
    @Published var fps: Int = 0
}
