import CommonCrypto
import CryptoKit
import Foundation

enum Msg {
    static let info: UInt8 = 0x01, frame: UInt8 = 0x02, cursor: UInt8 = 0x03, pong: UInt8 = 0x04, notice: UInt8 = 0x05, bye: UInt8 = 0x06,
               fileBegin: UInt8 = 0x07, fileChunk: UInt8 = 0x08, fileEnd: UInt8 = 0x09, uploadResult: UInt8 = 0x0A,
               video: UInt8 = 0x0B, videoEx: UInt8 = 0x0C, status: UInt8 = 0x0D
    static let hello: UInt8 = 0x10, settings: UInt8 = 0x11, ack: UInt8 = 0x12, refresh: UInt8 = 0x13, fileCancel: UInt8 = 0x14,
               uploadBegin: UInt8 = 0x15, uploadChunk: UInt8 = 0x16, uploadEnd: UInt8 = 0x17, statusQuery: UInt8 = 0x18,
               mouseAbs: UInt8 = 0x20, mouseRel: UInt8 = 0x21, mouseButton: UInt8 = 0x22, wheel: UInt8 = 0x23,
               key: UInt8 = 0x30, text: UInt8 = 0x31, sas: UInt8 = 0x32, power: UInt8 = 0x40, ping: UInt8 = 0x50
}

struct ClosedError: Error {}
struct CryptoError: Error {}

struct Writer {
    var data: Data
    init(_ type: UInt8, reserve: Int = 32) {
        data = Data(capacity: reserve)
        data.append(type)
    }
    func u8(_ v: UInt8) -> Writer { var w = self; w.data.append(v); return w }
    func u16(_ v: Int) -> Writer { be(UInt16(truncatingIfNeeded: v)) }
    func u32(_ v: UInt32) -> Writer { be(v) }
    func u64(_ v: UInt64) -> Writer { be(v) }
    func raw(_ d: Data) -> Writer { var w = self; w.data.append(d); return w }
    func str(_ s: String) -> Writer { raw(Data(s.utf8)) }
    private func be<T: FixedWidthInteger>(_ v: T) -> Writer {
        var w = self
        withUnsafeBytes(of: v.bigEndian) { w.data.append(contentsOf: $0) }
        return w
    }
}

struct Reader {
    private let d: Data
    private var p: Int
    init(_ d: Data, at offset: Int) { self.d = d; p = min(d.startIndex + offset, d.endIndex) }
    mutating func take(_ n: Int) throws -> Data {
        guard d.endIndex - p >= n else { throw CryptoError() }
        defer { p += n }
        return d[p..<(p + n)]
    }
    mutating func u8() throws -> UInt8 { try take(1).first! }
    mutating func u16() throws -> UInt16 { try take(2).reduce(0) { $0 << 8 | UInt16($1) } }
    mutating func u32() throws -> UInt32 { try take(4).reduce(0) { $0 << 8 | UInt32($1) } }
    mutating func u64() throws -> UInt64 { try take(8).reduce(0) { $0 << 8 | UInt64($1) } }
    mutating func i16() throws -> Int { Int(Int16(bitPattern: try u16())) }
    mutating func f32() throws -> Float { Float(bitPattern: try u32()) }
    mutating func rest() -> Data { defer { p = d.endIndex }; return d[p..<d.endIndex] }
    mutating func text() -> String { String(decoding: rest(), as: UTF8.self) }
}

final class SecureChannel {
    enum Handshake { case ok(SecureChannel), gone, garbage, outdated }

    private static let maxFrame = 32 * 1024 * 1024

    private let fd: Int32
    private let sendKey: SymmetricKey, recvKey: SymmetricKey
    private var sendCounter: UInt64 = 0, recvCounter: UInt64 = 0
    private let sendLock = NSLock(), fdLock = NSLock()
    private var closed = false

    private init(fd: Int32, send: SymmetricKey, recv: SymmetricKey) {
        self.fd = fd
        sendKey = send
        recvKey = recv
    }

    private static let stretchLock = NSLock()
    private static var stretched: (code: String, key: Data)?

    private static func stretch(_ code: String) throws -> Data {
        try stretchLock.locked {
            if let s = stretched, s.code == code { return s.key }
            let salt = Array("apart-v2".utf8)
            var out = [UInt8](repeating: 0, count: 32)
            guard CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), code, code.utf8.count, salt, salt.count,
                                       CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000, &out, 32) == kCCSuccess else { throw CryptoError() }
            stretched = (code, Data(out))
            return Data(out)
        }
    }

    static func accept(_ fd: Int32, code: String) throws -> Handshake {
        let version: UInt8 = code.utf8.count < 16 ? 2 : 1
        let magic = Data("APRT".utf8) + [version]
        guard let head = readExact(fd, 4) else { return .gone }
        guard Array(head) == [0, 0, 0, 37] else { return .garbage }
        guard let body = readExact(fd, 37) else { return .gone }
        guard body.prefix(4) == magic.prefix(4) else { return .garbage }
        guard body.prefix(5) == magic else { return .outdated }
        let nonceC = Data(body.suffix(32))
        let nonceS = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        try writeAll(fd, Data([0, 0, 0, 37]) + magic + nonceS)
        let ikm = SymmetricKey(data: try version == 2 ? stretch(code) : Data(code.utf8))
        func key(_ info: String) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(inputKeyMaterial: ikm, salt: nonceC + nonceS, info: Data(info.utf8), outputByteCount: 32)
        }
        return .ok(SecureChannel(fd: fd, send: key("apart-v\(version) s2c"), recv: key("apart-v\(version) c2s")))
    }

    private static func nonce(_ counter: UInt64) throws -> AES.GCM.Nonce {
        try AES.GCM.Nonce(data: Data(count: 4) + withUnsafeBytes(of: counter.bigEndian) { Data($0) })
    }

    func send(_ body: Data) throws {
        try sendLock.locked {
            let box = try AES.GCM.seal(body, using: sendKey, nonce: SecureChannel.nonce(sendCounter))
            sendCounter += 1
            var out = Data(capacity: 4 + box.ciphertext.count + 16)
            withUnsafeBytes(of: UInt32(box.ciphertext.count + 16).bigEndian) { out.append(contentsOf: $0) }
            out.append(box.ciphertext)
            out.append(box.tag)
            try SecureChannel.writeAll(fd, out)
        }
    }

    func send(_ type: UInt8, _ text: String) throws { try send(Writer(type).str(text).data) }

    func receive() throws -> Data? {
        guard let head = SecureChannel.readExact(fd, 4) else { return nil }
        let len = head.reduce(0) { $0 << 8 | Int($1) }
        guard len >= 16, len <= SecureChannel.maxFrame else { throw CryptoError() }
        guard let body = SecureChannel.readExact(fd, len) else { return nil }
        guard let box = try? AES.GCM.SealedBox(nonce: SecureChannel.nonce(recvCounter), ciphertext: body.prefix(len - 16), tag: body.suffix(16)),
              let plain = try? AES.GCM.open(box, using: recvKey) else { throw CryptoError() }
        recvCounter += 1
        return plain
    }

    func shutdown() { fdLock.locked { if !closed { _ = Darwin.shutdown(fd, SHUT_RDWR) } } }

    func close() {
        fdLock.locked {
            if !closed { Darwin.close(fd) }
            closed = true
        }
    }

    private static func writeAll(_ fd: Int32, _ d: Data) throws {
        try d.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            var p = 0
            while p < raw.count {
                let n = Darwin.send(fd, raw.baseAddress! + p, min(raw.count - p, 1 << 20), 0)
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { throw ClosedError() }
                p += n
            }
        }
    }

    private static func readExact(_ fd: Int32, _ count: Int) -> Data? {
        var d = Data(count: count)
        let ok = d.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) -> Bool in
            var p = 0
            while p < count {
                let n = Darwin.recv(fd, raw.baseAddress! + p, count - p, 0)
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { return false }
                p += n
            }
            return true
        }
        return ok ? d : nil
    }
}
