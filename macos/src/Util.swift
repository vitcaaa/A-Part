import AppKit
import CryptoKit

let kVersion = "rev.1"
let kDefaultPort = 31313, kMaxPort = 65535

struct TextError: Error {
    let text: String
    init(_ text: String) { self.text = text }
}

func env(_ name: String) -> String? {
    guard let v = ProcessInfo.processInfo.environment[name], !v.isEmpty else { return nil }
    return v
}

enum Paths {
    static let data: URL = {
        if let p = env("APART_DATA_DIR") { return URL(fileURLWithPath: p, isDirectory: true) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("APart", isDirectory: true)
    }()
    static let uploads: URL = {
        if let p = env("APART_UPLOAD_DIR") { return URL(fileURLWithPath: p, isDirectory: true) }
        return FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
    }()
    static var config: URL { data.appendingPathComponent("config.json") }
    static var log: URL { data.appendingPathComponent("log.txt") }
}

func now() -> Double {
    var t = timespec()
    clock_gettime(CLOCK_MONOTONIC, &t)
    return Double(t.tv_sec) + Double(t.tv_nsec) / 1e9
}

extension NSLock {
    @discardableResult
    func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}

final class Atomic<T> {
    private let lock = NSLock()
    private var v: T
    init(_ v: T) { self.v = v }
    var value: T {
        get { lock.locked { v } }
        set { lock.locked { v = newValue } }
    }
    func exchange(_ new: T) -> T { lock.locked { let old = v; v = new; return old } }
}

func startThread(_ name: String, _ body: @escaping () -> Void) {
    let t = Thread(block: body)
    t.name = name
    t.qualityOfService = .userInteractive
    t.stackSize = 1 << 20
    t.start()
}

func commonTimer(_ interval: TimeInterval, _ body: @escaping () -> Void) -> Timer {
    let t = Timer(timeInterval: interval, repeats: true) { _ in body() }
    RunLoop.main.add(t, forMode: .common)
    return t
}

private let logLock = NSLock()
private let logTime: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    return f
}()

func log(_ text: String) {
    logLock.locked {
        let line = logTime.string(from: Date()) + "  " + text + "\n"
        if env("APART_LOG_STDERR") != nil { FileHandle.standardError.write(Data(line.utf8)) }
        let fm = FileManager.default
        try? fm.createDirectory(at: Paths.data, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let path = Paths.log.path
        if let size = (try? fm.attributesOfItem(atPath: path))?[.size] as? Int, size > 1 << 20 {
            let old = path + ".old"
            try? fm.removeItem(atPath: old)
            try? fm.moveItem(atPath: path, toPath: old)
        }
        if !fm.fileExists(atPath: path) { fm.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o600]) }
        guard let h = FileHandle(forWritingAtPath: path) else { return }
        defer { try? h.close() }
        _ = try? h.seekToEnd()
        try? h.write(contentsOf: Data(line.utf8))
    }
}

final class Config {
    static let shared = Config()

    private let lock = NSLock()
    private var code_ = "", port_ = kDefaultPort, language_: String?, lockAllowed_ = true

    static let minCode = 10

    var code: String { lock.locked { code_ } }
    var normalizedCode: String { Config.normalize(code) }
    var port: Int { lock.locked { port_ } }
    var lockAllowed: Bool { lock.locked { lockAllowed_ } }
    var language: String? { lock.locked { language_ } }

    private init() {
        if let d = try? Data(contentsOf: Paths.config), let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] {
            if let c = j["Code"] as? String, Config.normalize(c).count >= Config.minCode { code_ = c }
            if let p = j["Port"] as? Int, p > 0, p <= kMaxPort { port_ = p }
            language_ = j["Language"] as? String
            lockAllowed_ = j["LockAllowed"] as? Bool ?? true
        }
        if code_.isEmpty {
            code_ = Config.newCode()
            if !save() { log("the configuration could not be saved") }
        }
    }

    func changeCode() -> Bool {
        lock.locked {
            let old = code_
            code_ = Config.newCode()
            if save() { return true }
            code_ = old
            return false
        }
    }

    func changePort(_ port: Int) -> Bool {
        lock.locked {
            let old = port_
            port_ = port
            if save() { return true }
            port_ = old
            return false
        }
    }

    func setLanguage(_ id: String) {
        lock.locked {
            language_ = id
            _ = save()
        }
    }

    func allowLock(_ on: Bool) {
        lock.locked {
            lockAllowed_ = on
            if !save() { log("the configuration could not be saved") }
        }
    }

    private func save() -> Bool {
        var j: [String: Any] = ["Code": code_, "Port": port_, "LockAllowed": lockAllowed_]
        if let l = language_ { j["Language"] = l }
        guard let d = try? JSONSerialization.data(withJSONObject: j, options: [.prettyPrinted, .sortedKeys]) else { return false }
        let fm = FileManager.default
        try? fm.createDirectory(at: Paths.data, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let tmp = Paths.config.path + ".tmp"
        try? fm.removeItem(atPath: tmp)
        guard fm.createFile(atPath: tmp, contents: d, attributes: [.posixPermissions: 0o600]) else { return false }
        return rename(tmp, Paths.config.path) == 0
    }

    static func newCode() -> String {
        let abc = Array("ABCDEFGHJKMNPQRSTUVWXYZ23456789")
        var g = SystemRandomNumberGenerator()
        var s = ""
        for i in 0..<10 {
            if i > 0 && i % 5 == 0 { s += "-" }
            s.append(abc.randomElement(using: &g)!)
        }
        return s
    }

    static func normalize(_ code: String) -> String {
        String(code.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) })
    }
}

func fixedTimeEquals(_ a: String, _ b: String) -> Bool {
    let x = Data(SHA256.hash(data: Data(a.utf8))), y = Data(SHA256.hash(data: Data(b.utf8)))
    return zip(x, y).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
}

func hostName() -> String { Host.current().localizedName ?? ProcessInfo.processInfo.hostName }
