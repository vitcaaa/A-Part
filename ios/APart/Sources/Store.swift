import SwiftUI
import Security

enum Quality: String, CaseIterable, Identifiable {
    case economy, balanced, sharp, native
    var id: String { rawValue }
    var title: String {
        switch self {
        case .economy: L(.qEconomy)
        case .balanced: L(.qBalanced)
        case .sharp: L(.qSharp)
        case .native: L(.qNative)
        }
    }
    var detail: String {
        switch self {
        case .economy: L(.qEconomyNote)
        case .balanced: L(.qBalancedNote)
        case .sharp: L(.qSharpNote)
        case .native: L(.qNativeNote)
        }
    }
    var maxWidth: Int {
        switch self {
        case .economy: 1280
        case .balanced: 1920
        case .sharp: 2560
        case .native: 0
        }
    }
    var jpeg: Int {
        switch self {
        case .economy: 45
        case .balanced: 62
        case .sharp: 78
        case .native: 90
        }
    }
    var bitrate: Int {
        switch self {
        case .economy: 2500
        case .balanced: 6000
        case .sharp: 12000
        case .native: 20000
        }
    }
}

enum MouseMode: String, CaseIterable, Identifiable {
    case trackpad, touch
    var id: String { rawValue }
    var title: String { L(self == .trackpad ? .mouseTrackpad : .mouseTouch) }
    var symbol: String { self == .trackpad ? "rectangle.and.hand.point.up.left" : "hand.point.up.left" }
}

struct NicInfo: Codable, Hashable {
    var mac: String
    var name: String
    var ip: String
    var wired: Bool
    var up: Bool?
}

final class Computer: ObservableObject, Identifiable {
    struct Saved: Codable {
        var name = "", host = "", port = 31313
        var mac = "", wolHost = "", wolPort = 31313
        var pcName = "", nics: [NicInfo] = []
        var encoders: [String] = [], outdated = false
        var os: String?, noStatus: Bool?
    }

    let id: String
    @Published private var saved: Saved { didSet { if kept { save() } } }
    @Published var code: String { didSet { if kept { Keychain.set(code, for: "code." + id) } } }
    private var kept = false

    init(id: String = UUID().uuidString, code: String = "", saved: Saved = Saved()) {
        self.id = id
        self.code = code
        self.saved = saved
    }

    static func load(_ id: String) -> Computer? {
        guard let d = UserDefaults.standard.data(forKey: "computer." + id), let s = try? JSONDecoder().decode(Saved.self, from: d) else { return nil }
        let c = Computer(id: id, code: Keychain.get("code." + id) ?? "", saved: s)
        c.kept = true
        return c
    }

    func keep() {
        kept = true
        save()
        Keychain.set(code, for: "code." + id)
    }

    func forget() {
        kept = false
        UserDefaults.standard.removeObject(forKey: "computer." + id)
        Keychain.set("", for: "code." + id)
    }

    private func save() { UserDefaults.standard.set(try? JSONEncoder().encode(saved), forKey: "computer." + id) }

    var name: String { get { saved.name } set { saved.name = newValue } }
    var host: String { get { saved.host } set { saved.host = newValue } }
    var port: Int { get { saved.port } set { saved.port = newValue } }
    var macAddress: String { get { saved.mac } set { saved.mac = newValue } }
    var wolHost: String { get { saved.wolHost } set { saved.wolHost = newValue } }
    var wolPort: Int { get { saved.wolPort } set { saved.wolPort = newValue } }
    var pcName: String { saved.pcName }
    var nics: [NicInfo] { saved.nics }
    var encoders: [String] { saved.encoders }
    var outdated: Bool { saved.outdated }
    var os: String? { saved.os }

    var asksStatus: Bool { saved.noStatus != true }
    private var statusMisses = 0

    func heard(_ reply: ProbeReply, asked: Bool) {
        if asked {
            statusMisses = reply.refused ? statusMisses + 1 : 0
            if statusMisses >= 2 { saved.noStatus = true }
        }
        if let os = reply.os, os != saved.os { saved.os = os }
    }

    var trimmedHost: String { host.trimmingCharacters(in: .whitespacesAndNewlines) }
    var isConfigured: Bool { !trimmedHost.isEmpty && Store.normalize(code).count >= 10 && (1...65535).contains(port) }
    var isEmpty: Bool { trimmedHost.isEmpty && code.isEmpty && name.isEmpty }
    var effectiveWolHost: String {
        let h = wolHost.trimmingCharacters(in: .whitespacesAndNewlines)
        return h.isEmpty ? trimmedHost : h
    }
    var displayName: String {
        for s in [name.trimmingCharacters(in: .whitespacesAndNewlines), pcName, trimmedHost] where !s.isEmpty { return s }
        return L(.myComputer)
    }

    func remember(_ info: ServerInfo) {
        var s = saved
        if !info.host.isEmpty { s.pcName = info.host }
        s.os = info.os ?? "windows"
        s.noStatus = nil
        statusMisses = 0
        if let e = info.encoders { s.encoders = e }
        s.outdated = info.codec == nil && info.encoders == nil
        if !info.nics.isEmpty {
            s.nics = info.nics
            if WakeOnLan.parseMac(s.mac) == nil, let wired = info.nics.first(where: { $0.wired }) ?? info.nics.first { s.mac = wired.mac }
        }
        saved = s
    }

    func tidy() {
        var s = saved
        s.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        s.host = trimmedHost
        s.mac = WakeOnLan.formatMac(macAddress)
        s.noStatus = nil
        statusMisses = 0
        saved = s
    }
}

final class Store: ObservableObject {
    private let d = UserDefaults.standard

    @Published var language: AppLanguage {
        didSet { L10n.use(language); d.set(language.rawValue, forKey: "language") }
    }
    @Published var languageChosen: Bool { didSet { d.set(languageChosen, forKey: "languageChosen") } }

    @Published private(set) var computers: [Computer] = []

    @Published var quality: Quality { didSet { d.set(quality.rawValue, forKey: "quality") } }
    @Published var fps: Int { didSet { d.set(fps, forKey: "fps") } }
    @Published var mouseMode: MouseMode { didSet { d.set(mouseMode.rawValue, forKey: "mouseMode") } }
    @Published var cursorSpeed: Double { didSet { d.set(cursorSpeed, forKey: "cursorSpeed") } }
    @Published var videoCodec: VideoCodec { didSet { d.set(videoCodec.rawValue, forKey: "videoCodec") } }
    @Published var screenLockDefault: Bool { didSet { d.set(screenLockDefault, forKey: "screenLockDefault") } }

    init() {
        let saved = AppLanguage(rawValue: d.string(forKey: Store.isDemo ? "uiLanguage" : "language") ?? "") ?? .system
        language = saved
        languageChosen = Store.isDemo ? d.string(forKey: "uiDemoMode") != "language" : d.bool(forKey: "languageChosen")
        L10n.use(saved)
        quality = Quality(rawValue: d.string(forKey: "quality") ?? "") ?? .balanced
        fps = d.object(forKey: "fps") as? Int ?? 30
        mouseMode = MouseMode(rawValue: d.string(forKey: "mouseMode") ?? "") ?? .trackpad
        cursorSpeed = d.object(forKey: "cursorSpeed") as? Double ?? 1.0
        videoCodec = VideoCodec(rawValue: d.string(forKey: "videoCodec") ?? "") ?? .h264
        screenLockDefault = d.object(forKey: "screenLockDefault") as? Bool ?? true
        if d.string(forKey: "uiDemoMode") == "settingsAV1" { videoCodec = .av1 }
        if Store.isDemo { loadDemo() } else { load() }
    }

    private func loadDemo() {
        let mode = d.string(forKey: "uiDemoMode") ?? ""
        guard mode != "setup" else { return }
        func demo(_ id: String, _ name: String, _ host: String, _ os: String) -> Computer {
            Computer(id: id, code: "ABCDE-FGHJK", saved: .init(host: host, mac: "00:11:22:33:44:55", pcName: name, encoders: ["h264", "hevc", "av1"],
                                                               outdated: id == "1" && mode.hasPrefix("outdated"), os: os))
        }
        computers = [demo("1", "DESKTOP-PC", "203.0.113.10", "windows")]
        if mode != "wake" && mode != "timeout" { computers.append(demo("2", "MacBook Pro", "203.0.113.24", "macos")) }
    }

    private func load() {
        if let ids = d.stringArray(forKey: "computers") {
            computers = ids.compactMap(Computer.load)
        } else if let host = d.string(forKey: "host"), !host.isEmpty {
            var old = Computer.Saved(host: host)
            old.port = d.object(forKey: "port") as? Int ?? 31313
            old.mac = d.string(forKey: "mac") ?? ""
            old.wolHost = d.string(forKey: "wolHost") ?? ""
            old.wolPort = d.object(forKey: "wolPort") as? Int ?? 31313
            old.pcName = d.string(forKey: "pcName") ?? ""
            old.nics = d.data(forKey: "nics").flatMap { try? JSONDecoder().decode([NicInfo].self, from: $0) } ?? []
            old.encoders = d.stringArray(forKey: "pcEncoders") ?? []
            old.outdated = d.bool(forKey: "pcOutdated")
            add(Computer(id: UUID().uuidString, code: Keychain.get("code") ?? "", saved: old))
            for key in ["host", "port", "mac", "wolHost", "wolPort", "pcName", "nics", "pcEncoders", "pcOutdated"] { d.removeObject(forKey: key) }
            Keychain.set("", for: "code")
        }
    }

    func add(_ c: Computer) {
        guard !computers.contains(where: { $0.id == c.id }) else { return }
        computers.append(c)
        guard !Store.isDemo else { return }
        c.keep()
        d.set(computers.map(\.id), forKey: "computers")
    }

    func remove(_ c: Computer) {
        computers.removeAll { $0.id == c.id }
        guard !Store.isDemo else { return }
        c.forget()
        d.set(computers.map(\.id), forKey: "computers")
    }

    static let isDemo = UserDefaults.standard.string(forKey: "uiDemoMode") != nil

    static func normalize(_ code: String) -> String {
        String(String.UnicodeScalarView(code.uppercased().unicodeScalars.filter {
            (65...90).contains($0.value) || (48...57).contains($0.value)
        }))
    }
}

enum Keychain {
    private static let service = "com.apart.remote"

    static func set(_ value: String, for key: String) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: service,
                                   kSecAttrAccount as String: key]
        SecItemDelete(base as CFDictionary)
        guard !value.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    static func get(_ key: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: key,
                                kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
