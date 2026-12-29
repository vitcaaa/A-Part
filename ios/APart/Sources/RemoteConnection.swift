import Foundation
import Network
import CommonCrypto
import CryptoKit
import CoreGraphics
import ImageIO
import CoreMedia
import Security

enum Msg {
    static let info: UInt8 = 0x01, frame: UInt8 = 0x02, cursor: UInt8 = 0x03, pong: UInt8 = 0x04,
               notice: UInt8 = 0x05, bye: UInt8 = 0x06,
               fileBegin: UInt8 = 0x07, fileChunk: UInt8 = 0x08, fileEnd: UInt8 = 0x09, uploadResult: UInt8 = 0x0A,
               video: UInt8 = 0x0B, videoEx: UInt8 = 0x0C, status: UInt8 = 0x0D
    static let hello: UInt8 = 0x10, settings: UInt8 = 0x11, ack: UInt8 = 0x12, refresh: UInt8 = 0x13, fileCancel: UInt8 = 0x14,
               uploadBegin: UInt8 = 0x15, uploadChunk: UInt8 = 0x16, uploadEnd: UInt8 = 0x17, statusQuery: UInt8 = 0x18,
               mouseAbs: UInt8 = 0x20, mouseRel: UInt8 = 0x21, mouseButton: UInt8 = 0x22, wheel: UInt8 = 0x23,
               key: UInt8 = 0x30, text: UInt8 = 0x31, sas: UInt8 = 0x32,
               power: UInt8 = 0x40, ping: UInt8 = 0x50
}

struct MonitorDesc: Codable, Hashable {
    var index: Int
    var width: Int
    var height: Int
    var primary: Bool
    var name: String
}

struct ServerInfo: Codable {
    var host: String
    var version: String
    var monitors: [MonitorDesc]
    var monitor: Int
    var nics: [NicInfo]
    var desktop: String
    var codec: String?
    var encoder: String?
    var encoders: [String]?
    var os: String?
    var screenLock: Bool?

    var isMac: Bool { os == "macos" }
}

extension Data {
    mutating func be16(_ v: UInt16) { append(UInt8(v >> 8)); append(UInt8(v & 0xFF)) }
    mutating func be32(_ v: UInt32) { for s in stride(from: 24, through: 0, by: -8) { append(UInt8((v >> UInt32(s)) & 0xFF)) } }
    mutating func be64(_ v: UInt64) { for s in stride(from: 56, through: 0, by: -8) { append(UInt8((v >> UInt64(s)) & 0xFF)) } }
    mutating func beF32(_ v: Float) { be32(v.bitPattern) }
}

struct Reader {
    let d: Data
    var p: Int
    init(_ d: Data, at offset: Int = 0) { self.d = d; self.p = d.startIndex + offset }
    var remaining: Int { d.endIndex - p }
    mutating func u8() -> UInt8 { defer { p += 1 }; return d[p] }
    mutating func u16() -> UInt16 { UInt16(u8()) << 8 | UInt16(u8()) }
    mutating func u32() -> UInt32 { UInt32(u16()) << 16 | UInt32(u16()) }
    mutating func u64() -> UInt64 { UInt64(u32()) << 32 | UInt64(u32()) }
    mutating func bytes(_ n: Int) -> Data { defer { p += n }; return d.subdata(in: p..<(p + n)) }
}

final class RemoteConnection {
    enum Event {
        case info(ServerInfo, first: Bool)
        case frame(CGImage)
        case video(CMSampleBuffer, width: Int, height: Int)
        case cursor(x: Int, y: Int, shape: UInt8, visible: Bool)
        case pong(rttMs: Int)
        case notice(String)
        case fileStarted(id: UInt32, name: String, size: Int64)
        case fileProgress(id: UInt32, received: Int64)
        case fileDone(id: UInt32, url: URL)
        case fileFailed(id: UInt32, reason: String)
        case uploadStarted(id: UInt32, name: String, size: Int64)
        case uploadProgress(id: UInt32, sent: Int64)
        case uploadDone(id: UInt32, savedAs: String)
        case uploadFailed(id: UInt32, reason: String)
        case closed(String)
    }

    enum CloseReason {
        case byComputer
        case lost(String?)
        case corrupt
        case text(String)
    }

    var onEvent: ((Event) -> Void)?

    private let queue = DispatchQueue(label: "apart.net", qos: .userInteractive)
    private let decodeQueue = DispatchQueue(label: "apart.decode", qos: .userInteractive)
    private var conn: NWConnection?
    private let host: String, port: UInt16, code: String
    private let helloJSON: Data

    private var nonceC = Data()
    private var sendKey: SymmetricKey?, recvKey: SymmetricKey?
    private var sendCtr: UInt64 = 0, recvCtr: UInt64 = 0
    private var gotInfo = false
    private var finished = false
    private var pingTimer: DispatchSourceTimer?

    private final class Incoming {
        let name: String, size: Int64, url: URL, handle: FileHandle
        var received: Int64 = 0
        var lastReport = Date.distantPast
        init(name: String, size: Int64, url: URL, handle: FileHandle) {
            self.name = name; self.size = size; self.url = url; self.handle = handle
        }
    }
    private var incoming: [UInt32: Incoming] = [:]

    private final class Outgoing {
        let name: String, size: Int64, url: URL, handle: FileHandle, scoped: Bool, deleteAfter: Bool
        var sent: Int64 = 0
        var lastReport = Date.distantPast
        init(name: String, size: Int64, url: URL, handle: FileHandle, scoped: Bool, deleteAfter: Bool) {
            self.name = name; self.size = size; self.url = url; self.handle = handle
            self.scoped = scoped; self.deleteAfter = deleteAfter
        }
    }
    private var outgoing: [UInt32: Outgoing] = [:]
    private var uploadSeq: UInt32 = 0

    private var canvas: CGContext?
    private var canvasW = 0, canvasH = 0

    private let version: UInt8

    private static let stretchLock = NSLock()
    nonisolated(unsafe) private static var stretched: [String: Data] = [:]

    private static func stretch(_ code: String) -> Data {
        stretchLock.withLock {
            if let key = stretched[code] { return key }
            let salt = Array("apart-v2".utf8)
            var out = [UInt8](repeating: 0, count: 32)
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), code, code.utf8.count, salt, salt.count,
                                 CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000, &out, 32)
            stretched[code] = Data(out)
            return Data(out)
        }
    }

    fileprivate static func version(for code: String) -> UInt8 { code.count < 16 ? 2 : 1 }

    fileprivate static func keys(code: String, salt: Data) -> (c2s: SymmetricKey, s2c: SymmetricKey) {
        let v = version(for: code)
        let ikm = SymmetricKey(data: v == 2 ? stretch(code) : Data(code.utf8))
        func key(_ way: String) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(inputKeyMaterial: ikm, salt: salt, info: Data("apart-v\(v) \(way)".utf8), outputByteCount: 32)
        }
        return (key("c2s"), key("s2c"))
    }

    init(_ computer: Computer, hello: [String: Any]) {
        host = computer.trimmedHost
        port = UInt16(clamping: computer.port)
        let code = Store.normalize(computer.code)
        self.code = code
        version = Self.version(for: code)
        self.helloJSON = (try? JSONSerialization.data(withJSONObject: hello)) ?? Data("{}".utf8)
    }

    func start() {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        tcp.connectionTimeout = 10
        let params = NWParameters(tls: nil, tcp: tcp)
        guard let p = NWEndpoint.Port(rawValue: port) else { finish(.text(L(.ePort))); return }
        let c = NWConnection(host: NWEndpoint.Host(host), port: p, using: params)
        conn = c
        c.stateUpdateHandler = { [weak self] st in self?.handle(st) }
        c.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 15) { [weak self] in
            guard let self, !self.gotInfo, !self.finished else { return }
            self.finish(.text(L(.eNoAnswer)))
        }
    }

    func stop() {
        queue.async { [weak self] in self?.finish(nil) }
    }

    func send(_ type: UInt8, _ payload: Data = Data()) {
        queue.async { [weak self] in
            guard let self, self.sendKey != nil, !self.finished else { return }
            var m = Data([type]); m.append(payload)
            self.sendEncrypted(m)
        }
    }

    func sendJSON(_ type: UInt8, _ obj: [String: Any]) {
        send(type, (try? JSONSerialization.data(withJSONObject: obj)) ?? Data())
    }

    func sendJSONAndStop(_ type: UInt8, _ obj: [String: Any]) {
        let payload = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data()
        queue.async { [weak self] in
            guard let self else { return }
            guard self.sendKey != nil, !self.finished else { self.finish(nil); return }
            var m = Data([type]); m.append(payload)
            self.sendEncrypted(m) { [weak self] in self?.queue.async { self?.finish(nil) } }
            self.queue.asyncAfter(deadline: .now() + 1) { [weak self] in self?.finish(nil) }
        }
    }

    private func handle(_ st: NWConnection.State) {
        switch st {
        case .ready:
            nonceC = Self.randomBytes(32)
            var hello = Data("APRT".utf8); hello.append(version); hello.append(nonceC)
            sendFrame(hello)
            readFrame { [weak self] body in self?.serverHello(body) }
        case .waiting(let e):
            finish(.text(L(.eUnavailable, Self.describe(e))))
        case .failed(let e):
            finish(.lost(Self.describe(e)))
        default:
            break
        }
    }

    private static func describe(_ e: NWError) -> String {
        switch e {
        case .posix(let code):
            switch code {
            case .ECONNREFUSED: return L(.eRefused)
            case .ETIMEDOUT: return L(.eTimedOut)
            case .ENETUNREACH, .EHOSTUNREACH: return L(.eNoRoute)
            case .ECONNRESET: return L(.eReset)
            default: return e.localizedDescription
            }
        case .dns: return L(.eDns)
        default: return e.localizedDescription
        }
    }

    private func serverHello(_ body: Data) {
        guard body.count == 37, body.prefix(4) == Data("APRT".utf8), body[body.startIndex + 4] == version else {
            finish(.text(L(.eNotApart)))
            return
        }
        let nonceS = body.suffix(32)
        var salt = nonceC; salt.append(nonceS)
        let keys = Self.keys(code: code, salt: salt)
        sendKey = keys.c2s
        recvKey = keys.s2c
        var m = Data([Msg.hello]); m.append(helloJSON)
        sendEncrypted(m)
        readLoop()
    }

    private func readLoop() {
        readFrame { [weak self] body in
            guard let self else { return }
            guard let plain = self.open(body), !plain.isEmpty else {
                self.finish(.corrupt)
                return
            }
            self.dispatch(plain)
            if !self.finished { self.readLoop() }
        }
    }

    private func dispatch(_ m: Data) {
        let type = m[m.startIndex]
        let body = m.dropFirst()
        switch type {
        case Msg.info:
            guard let info = try? JSONDecoder().decode(ServerInfo.self, from: Data(body)) else { return }
            let first = !gotInfo
            gotInfo = true
            if first { startPing() }
            emit(.info(info, first: first))
        case Msg.frame:
            let data = Data(m)
            decodeQueue.async { [weak self] in self?.compose(data) }
        case Msg.video, Msg.videoEx:
            let data = Data(m)
            decodeQueue.async { [weak self] in self?.unpackVideo(data) }
        case Msg.cursor:
            var r = Reader(m, at: 1)
            guard r.remaining >= 6 else { return }
            let x = Int(r.u16()), y = Int(r.u16()), shape = r.u8(), vis = r.u8() != 0
            emit(.cursor(x: x, y: y, shape: shape, visible: vis))
        case Msg.pong:
            var r = Reader(m, at: 1)
            guard r.remaining >= 8 else { return }
            let sent = r.u64()
            let now = DispatchTime.now().uptimeNanoseconds
            emit(.pong(rttMs: Int((now &- sent) / 1_000_000)))
        case Msg.notice:
            emit(.notice(String(decoding: body, as: UTF8.self)))
        case Msg.bye:
            finish(.text(String(decoding: body, as: UTF8.self)))
        case Msg.fileBegin:
            var r = Reader(m, at: 1)
            guard r.remaining >= 12 else { return }
            let id = r.u32(), size = Int64(bitPattern: r.u64())
            let name = Self.safeName(String(decoding: r.bytes(r.remaining), as: UTF8.self))
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("apart-\(UUID().uuidString)")
            guard FileManager.default.createFile(atPath: url.path, contents: nil),
                  let h = try? FileHandle(forWritingTo: url) else {
                send(Msg.fileCancel, Self.be32(id))
                emit(.fileFailed(id: id, reason: L(.eFileCreate)))
                return
            }
            incoming[id] = Incoming(name: name, size: size, url: url, handle: h)
            emit(.fileStarted(id: id, name: name, size: size))
        case Msg.fileChunk:
            var r = Reader(m, at: 1)
            guard r.remaining >= 4 else { return }
            let id = r.u32()
            guard let f = incoming[id] else { return }
            let data = r.bytes(r.remaining)
            do { try f.handle.write(contentsOf: data) } catch {
                cancelFile(id)
                emit(.fileFailed(id: id, reason: L(.eNoSpace)))
                return
            }
            f.received += Int64(data.count)
            if Date().timeIntervalSince(f.lastReport) > 0.15 {
                f.lastReport = Date()
                emit(.fileProgress(id: id, received: f.received))
            }
        case Msg.uploadResult:
            var r = Reader(m, at: 1)
            guard r.remaining >= 5 else { return }
            let id = r.u32(), ok = r.u8() != 0
            let text = String(decoding: r.bytes(r.remaining), as: UTF8.self)
            if let o = outgoing.removeValue(forKey: id) { closeOutgoing(o) }
            emit(ok ? .uploadDone(id: id, savedAs: text) : .uploadFailed(id: id, reason: text))
        case Msg.fileEnd:
            var r = Reader(m, at: 1)
            guard r.remaining >= 5 else { return }
            let id = r.u32(), ok = r.u8() != 0
            guard let f = incoming.removeValue(forKey: id) else { return }
            try? f.handle.close()
            if ok, let dest = Self.saveToDocuments(f.url, name: f.name) {
                emit(.fileDone(id: id, url: dest))
            } else {
                try? FileManager.default.removeItem(at: f.url)
                emit(.fileFailed(id: id, reason: L(ok ? .eFileSave : .eFileStopped)))
            }
        default:
            break
        }
    }

    private var unpackers: [VideoCodec: VideoUnpacker] = [:]
    private var av1Software: AV1SoftwareDecoder?
    private var av1SoftwareMisses = 0
    private var lastKeyRequest = Date.distantPast

    private func unpackVideo(_ m: Data) {
        let ex = m[m.startIndex] == Msg.videoEx
        var r = Reader(m, at: 1)
        guard r.remaining >= (ex ? 10 : 9) else { return }
        let id = r.u32()
        let w = Int(r.u16()), h = Int(r.u16())
        _ = r.u8()
        let codec = ex ? (VideoCodec(wire: r.u8()) ?? .h264) : .h264
        let frame = r.bytes(r.remaining)
        var ack = Data(); ack.be32(id)
        send(Msg.ack, ack)
        if codec.softwareOnly {
            if av1Software == nil { av1Software = AV1SoftwareDecoder() }
            guard let dec = av1Software else { return }
            if let sample = dec.decode(frame) {
                av1SoftwareMisses = 0
                emit(.video(sample, width: w, height: h))
            } else {
                av1SoftwareMisses += 1
                if dec.lastError != 0 || av1SoftwareMisses >= 3 { requestKeyframe() }
            }
            return
        }
        let unpacker: VideoUnpacker
        if let u = unpackers[codec] { unpacker = u } else {
            unpacker = makeVideoUnpacker(codec)
            unpackers[codec] = unpacker
        }
        if let sample = unpacker.sampleBuffer(from: frame, width: w, height: h) {
            emit(.video(sample, width: w, height: h))
        } else {
            requestKeyframe()
        }
    }

    func requestKeyframe() {
        queue.async { [weak self] in
            guard let self, Date().timeIntervalSince(self.lastKeyRequest) > 1 else { return }
            self.lastKeyRequest = Date()
            self.send(Msg.refresh)
        }
    }

    private func compose(_ m: Data) {
        var r = Reader(m, at: 1)
        guard r.remaining >= 10 else { return }
        let id = r.u32()
        let w = Int(r.u16()), h = Int(r.u16()), n = Int(r.u16())
        if canvas == nil || w != canvasW || h != canvasH {
            canvas = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                               space: CGColorSpace(name: CGColorSpace.sRGB)!,
                               bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            canvas?.interpolationQuality = .none
            canvasW = w; canvasH = h
        }
        guard let ctx = canvas else { return }
        let opts = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        for _ in 0..<n {
            guard r.remaining >= 12 else { break }
            let x = Int(r.u16()), y = Int(r.u16()), tw = Int(r.u16()), th = Int(r.u16()), len = Int(r.u32())
            guard r.remaining >= len else { break }
            let jpeg = r.bytes(len)
            guard let src = CGImageSourceCreateWithData(jpeg as CFData, nil),
                  let img = CGImageSourceCreateImageAtIndex(src, 0, opts) else { continue }
            ctx.draw(img, in: CGRect(x: x, y: h - y - th, width: tw, height: th))
        }
        var ack = Data(); ack.be32(id)
        send(Msg.ack, ack)
        if let image = ctx.makeImage() { emit(.frame(image)) }
    }

    func cancelFileTransfer(_ id: UInt32) {
        queue.async { [weak self] in
            guard let self, self.incoming[id] != nil else { return }
            self.cancelFile(id)
            self.emit(.fileFailed(id: id, reason: L(.cancelled)))
        }
    }

    private func cancelFile(_ id: UInt32) {
        guard let f = incoming.removeValue(forKey: id) else { return }
        try? f.handle.close()
        try? FileManager.default.removeItem(at: f.url)
        send(Msg.fileCancel, Self.be32(id))
    }

    private static func be32(_ v: UInt32) -> Data { var d = Data(); d.be32(v); return d }

    private static func safeName(_ s: String) -> String {
        let cleaned = s.components(separatedBy: CharacterSet(charactersIn: "/\\:\0")).joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty || cleaned == "." || cleaned == ".." ? "file" : cleaned
    }

    private static func saveToDocuments(_ tmp: URL, name: String) -> URL? {
        let fm = FileManager.default
        guard let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first else { return nil }
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var dest = docs.appendingPathComponent(name)
        var n = 2
        while fm.fileExists(atPath: dest.path) {
            dest = docs.appendingPathComponent(ext.isEmpty ? "\(base) (\(n))" : "\(base) (\(n)).\(ext)")
            n += 1
        }
        do { try fm.moveItem(at: tmp, to: dest); return dest } catch { return nil }
    }

    private func startPing() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.5, repeating: 1.0)
        t.setEventHandler { [weak self] in
            var d = Data(); d.be64(DispatchTime.now().uptimeNanoseconds)
            self?.send(Msg.ping, d)
        }
        t.resume()
        pingTimer = t
    }

    private func emit(_ e: Event) {
        DispatchQueue.main.async { [weak self] in self?.onEvent?(e) }
    }

    private func finish(_ reason: CloseReason?) {
        guard !finished else { return }
        finished = true
        pingTimer?.cancel(); pingTimer = nil
        for (id, f) in incoming {
            try? f.handle.close()
            try? FileManager.default.removeItem(at: f.url)
            emit(.fileFailed(id: id, reason: L(.eLostShort)))
        }
        incoming.removeAll()
        for (id, o) in outgoing {
            closeOutgoing(o)
            emit(.uploadFailed(id: id, reason: L(.eLostShort)))
        }
        outgoing.removeAll()
        conn?.stateUpdateHandler = nil
        conn?.cancel()
        conn = nil
        guard let reason else { return }
        emit(.closed(message(reason)))
    }

    private func message(_ reason: CloseReason) -> String {
        if case .text(let s) = reason { return s }
        if !gotInfo && sendKey != nil { return L(.eCode) }
        switch reason {
        case .byComputer: return L(gotInfo ? .eClosed : .eBanned)
        case .lost(let why): return why.map { L(.eLost, $0) } ?? L(.eLostShort)
        case .corrupt: return L(.eCorrupt)
        case .text(let s): return s
        }
    }

    private func sendFrame(_ body: Data, sent: (() -> Void)? = nil) {
        var f = Data(capacity: body.count + 4)
        f.be32(UInt32(body.count))
        f.append(body)
        conn?.send(content: f, completion: .contentProcessed { _ in sent?() })
    }

    private func sendEncrypted(_ plain: Data, sent: (() -> Void)? = nil) {
        guard let key = sendKey,
              let nonce = try? AES.GCM.Nonce(data: Self.nonce(sendCtr)),
              let box = try? AES.GCM.seal(plain, using: key, nonce: nonce) else { return }
        sendCtr += 1
        var body = Data(box.ciphertext); body.append(box.tag)
        sendFrame(body, sent: sent)
    }

    func upload(url: URL, scoped: Bool, deleteAfter: Bool) {
        queue.async { [weak self] in self?.startUpload(url: url, scoped: scoped, deleteAfter: deleteAfter) }
    }

    func cancelUpload(_ id: UInt32) {
        queue.async { [weak self] in
            guard let self, let o = self.outgoing.removeValue(forKey: id) else { return }
            var m = Data([Msg.uploadEnd]); m.be32(id); m.append(0)
            self.sendEncrypted(m)
            self.closeOutgoing(o)
            self.emit(.uploadFailed(id: id, reason: L(.cancelled)))
        }
    }

    private func startUpload(url: URL, scoped: Bool, deleteAfter: Bool) {
        let name = url.lastPathComponent
        uploadSeq += 1
        let id = uploadSeq
        guard sendKey != nil, !finished,
              let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value,
              let handle = try? FileHandle(forReadingFrom: url) else {
            if scoped { url.stopAccessingSecurityScopedResource() }
            if deleteAfter { try? FileManager.default.removeItem(at: url) }
            emit(.uploadStarted(id: id, name: name, size: 0))
            emit(.uploadFailed(id: id, reason: L(finished ? .eNoConnection : .eFileOpen)))
            return
        }
        let o = Outgoing(name: name, size: size, url: url, handle: handle, scoped: scoped, deleteAfter: deleteAfter)
        outgoing[id] = o
        emit(.uploadStarted(id: id, name: name, size: size))
        var m = Data([Msg.uploadBegin]); m.be32(id); m.be64(UInt64(size)); m.append(Data(name.utf8))
        sendEncrypted(m)
        pump(id)
    }

    private func pump(_ id: UInt32) {
        guard !finished, let o = outgoing[id] else { return }
        let chunk: Data
        do { chunk = try o.handle.read(upToCount: 256 * 1024) ?? Data() } catch {
            outgoing.removeValue(forKey: id)
            var m = Data([Msg.uploadEnd]); m.be32(id); m.append(0)
            sendEncrypted(m)
            closeOutgoing(o)
            emit(.uploadFailed(id: id, reason: L(.eFileRead)))
            return
        }
        if chunk.isEmpty {
            var m = Data([Msg.uploadEnd]); m.be32(id); m.append(1)
            sendEncrypted(m)
            emit(.uploadProgress(id: id, sent: o.sent))
            return
        }
        var m = Data([Msg.uploadChunk]); m.be32(id); m.append(chunk)
        o.sent += Int64(chunk.count)
        if Date().timeIntervalSince(o.lastReport) > 0.15 {
            o.lastReport = Date()
            emit(.uploadProgress(id: id, sent: o.sent))
        }
        sendEncrypted(m) { [weak self] in self?.pump(id) }
    }

    private func closeOutgoing(_ o: Outgoing) {
        try? o.handle.close()
        if o.scoped { o.url.stopAccessingSecurityScopedResource() }
        if o.deleteAfter { try? FileManager.default.removeItem(at: o.url) }
    }

    private func open(_ body: Data) -> Data? {
        guard let key = recvKey, body.count >= 16,
              let nonce = try? AES.GCM.Nonce(data: Self.nonce(recvCtr)),
              let box = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: body.prefix(body.count - 16), tag: body.suffix(16)),
              let plain = try? AES.GCM.open(box, using: key) else { return nil }
        recvCtr += 1
        return plain
    }

    fileprivate static func nonce(_ ctr: UInt64) -> Data {
        var d = Data([0, 0, 0, 0]); d.be64(ctr); return d
    }

    private func readFrame(_ done: @escaping (Data) -> Void) {
        conn?.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self] hdr, _, complete, err in
            guard let self, !self.finished else { return }
            guard let hdr, hdr.count == 4 else {
                self.finish(err.map { .lost(Self.describe($0)) } ?? .byComputer)
                return
            }
            var r = Reader(hdr)
            let len = Int(r.u32())
            guard len > 0, len <= 64 * 1024 * 1024 else { self.finish(.corrupt); return }
            self.conn?.receive(minimumIncompleteLength: len, maximumLength: len) { body, _, _, err in
                guard !self.finished else { return }
                guard let body, body.count == len else {
                    self.finish(err.map { .lost(Self.describe($0)) } ?? .byComputer)
                    return
                }
                done(body)
            }
            _ = complete
        }
    }

    fileprivate static func randomBytes(_ n: Int) -> Data {
        var b = [UInt8](repeating: 0, count: n)
        _ = SecRandomCopyBytes(kSecRandomDefault, n, &b)
        return Data(b)
    }
}

struct ProbeReply: Sendable {
    var os: String?
    var locked: Bool?
    var refused = false
}

final class Probe: @unchecked Sendable {
    private let queue = DispatchQueue(label: "apart.probe")
    private let host: String, port: Int, code: String, ask: Bool
    private var conn: NWConnection?
    private var waiter: CheckedContinuation<ProbeReply?, Never>?
    private var connected = false, greeted = false

    private init(host: String, port: Int, code: String, ask: Bool) {
        self.host = host; self.port = port; self.code = code; self.ask = ask
    }

    @MainActor
    static func run(_ computer: Computer) async -> ProbeReply? {
        let ask = computer.asksStatus
        let probe = Probe(host: computer.trimmedHost, port: computer.port, code: Store.normalize(computer.code), ask: ask)
        let reply = await probe.answer()
        if let reply { computer.heard(reply, asked: ask) }
        return reply
    }

    private func answer() async -> ProbeReply? {
        await withCheckedContinuation { cont in
            queue.async {
                self.waiter = cont
                self.start()
            }
        }
    }

    private func start() {
        guard !host.isEmpty, (1...65535).contains(port), let p = NWEndpoint.Port(rawValue: UInt16(port)) else { finish(nil); return }
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 4
        let c = NWConnection(host: NWEndpoint.Host(host), port: p, using: NWParameters(tls: nil, tcp: tcp))
        conn = c
        c.stateUpdateHandler = { [weak self] st in
            guard let self else { return }
            switch st {
            case .ready: self.greet()
            case .failed, .waiting, .cancelled: self.lost()
            default: break
            }
        }
        c.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 3.5) { if !self.connected { self.finish(nil) } }
        queue.asyncAfter(deadline: .now() + 7) { self.finish(self.greeted ? ProbeReply() : nil) }
    }

    private func greet() {
        guard !connected else { return }
        connected = true
        let nonce = RemoteConnection.randomBytes(32)
        let magic = Data("APRT".utf8) + Data([RemoteConnection.version(for: code)])
        send(magic + nonce)
        receive { reply in
            guard reply.count == 37, reply.prefix(5) == magic else { self.finish(nil); return }
            self.greeted = true
            if self.ask { self.query(salt: nonce + reply.suffix(32)) } else { self.finish(ProbeReply()) }
        }
    }

    private func query(salt: Data) {
        struct Status: Decodable { var os: String?; var locked: Bool? }
        let keys = RemoteConnection.keys(code: code, salt: salt)
        guard let nonce = try? AES.GCM.Nonce(data: RemoteConnection.nonce(0)),
              let box = try? AES.GCM.seal(Data([Msg.statusQuery]), using: keys.c2s, nonce: nonce) else { finish(ProbeReply()); return }
        send(box.ciphertext + box.tag)
        receive { body in
            guard body.count > 16,
                  let sealed = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: body.prefix(body.count - 16), tag: body.suffix(16)),
                  let plain = try? AES.GCM.open(sealed, using: keys.s2c) else { self.lost(); return }
            var reply = ProbeReply()
            if plain.first == Msg.status, let status = try? JSONDecoder().decode(Status.self, from: Data(plain.dropFirst())) {
                reply.os = status.os
                reply.locked = status.locked
            }
            self.finish(reply)
        }
    }

    private func send(_ body: Data) {
        var frame = Data()
        frame.be32(UInt32(body.count))
        frame.append(body)
        conn?.send(content: frame, completion: .contentProcessed { _ in })
    }

    private func receive(_ done: @escaping (Data) -> Void) {
        conn?.receive(minimumIncompleteLength: 4, maximumLength: 4) { header, _, _, _ in
            guard let header, header.count == 4 else { self.lost(); return }
            var r = Reader(header)
            let size = Int(r.u32())
            guard (1...65536).contains(size) else { self.lost(); return }
            self.conn?.receive(minimumIncompleteLength: size, maximumLength: size) { body, _, _, _ in
                guard let body, body.count == size else { self.lost(); return }
                done(Data(body))
            }
        }
    }

    private func lost() { finish(greeted ? ProbeReply(refused: true) : nil) }

    private func finish(_ reply: ProbeReply?) {
        guard let w = waiter else { return }
        waiter = nil
        conn?.stateUpdateHandler = nil
        conn?.cancel()
        conn = nil
        w.resume(returning: reply)
    }
}
