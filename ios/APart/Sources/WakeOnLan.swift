import Foundation
import Network

enum WakeOnLan {
    static func parseMac(_ s: String) -> [UInt8]? {
        let hex = s.uppercased().filter { $0.isHexDigit }
        guard hex.count == 12 else { return nil }
        var out = [UInt8]()
        var i = hex.startIndex
        for _ in 0..<6 {
            let j = hex.index(i, offsetBy: 2)
            guard let b = UInt8(hex[i..<j], radix: 16) else { return nil }
            out.append(b)
            i = j
        }
        return out
    }

    static func formatMac(_ s: String) -> String {
        guard let b = parseMac(s) else { return s }
        return b.map { String(format: "%02X", $0) }.joined(separator: ":")
    }

    static func packet(_ mac: [UInt8]) -> Data {
        var d = Data(repeating: 0xFF, count: 6)
        for _ in 0..<16 { d.append(contentsOf: mac) }
        return d
    }

    enum WakeError: LocalizedError {
        case badMac, badAddress, network(String)
        var errorDescription: String? {
            switch self {
            case .badMac: L(.eMacUnknown)
            case .badAddress: L(.eWolAddress)
            case .network(let s): L(.eWolSend, s)
            }
        }
    }

    static func send(mac: String, host: String, port: Int) async throws {
        guard let m = parseMac(mac) else { throw WakeError.badMac }
        guard !host.isEmpty, let p = NWEndpoint.Port(rawValue: UInt16(clamping: port)), port > 0 else { throw WakeError.badAddress }
        let pkt = packet(m)
        let conn = NWConnection(host: NWEndpoint.Host(host), port: p, using: .udp)
        let queue = DispatchQueue(label: "apart.wol")
        defer { conn.cancel() }

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let gate = Once()
            let once: @Sendable (Result<Void, Error>) -> Void = { r in if gate.claim() { cont.resume(with: r) } }
            conn.stateUpdateHandler = { st in
                switch st {
                case .ready: once(.success(()))
                case .failed(let e), .waiting(let e): once(.failure(WakeError.network(e.localizedDescription)))
                default: break
                }
            }
            conn.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 5) { once(.failure(WakeError.network(L(.eTimeout)))) }
        }
        for i in 0..<5 {
            conn.send(content: pkt, completion: .contentProcessed { _ in })
            if i < 4 { try? await Task.sleep(for: .milliseconds(150)) }
        }
        try? await Task.sleep(for: .milliseconds(200))
    }
}

final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}
