import AppKit
import ApplicationServices

enum Permissions {
    static var screen: Bool { CGPreflightScreenCaptureAccess() }
    static var access: Bool { AXIsProcessTrusted() }
    static var all: Bool { screen && access }

    private static var shown = false

    static func request() {
        if !screen { CGRequestScreenCaptureAccess() }
        if !access { AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary) }
    }

    static func show() {
        guard !shown, env("APART_HEADLESS") == nil else { return }
        shown = true
        defer { shown = false }
        while true {
            let mark = { (on: Bool) in T(on ? .permGranted : .permMissing) }
            let buttons: [S] = [.permOpenScreen, .permOpenAccess, .permRestart, .later]
            switch Dialog.run(T(.permissionsTitle), T(.permissionsText, mark(screen), mark(access)), buttons: buttons.map { T($0) }) {
            case 0: request(); open("Privacy_ScreenCapture")
            case 1: request(); open("Privacy_Accessibility")
            case 2: App.restart(); return
            default: return
            }
        }
    }

    private static func open(_ pane: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }
}

enum LoginItem {
    private static let label = "com.apart.mac.login"
    private static var file: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("LaunchAgents/\(label).plist")
    }

    static var enabled: Bool { FileManager.default.fileExists(atPath: file.path) }

    static func set(_ on: Bool) {
        do {
            if !on { if enabled { try FileManager.default.removeItem(at: file) }; return }
            let plist: [String: Any] = ["Label": label, "RunAtLoad": true, "ProgramArguments": ["/usr/bin/open", "-g", Bundle.main.bundlePath]]
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: file, options: .atomic)
        } catch { log("login item: \(error.localizedDescription)") }
    }
}

enum Dialog {
    @discardableResult
    static func run(_ title: String, _ text: String, mono: String? = nil, buttons: [String] = ["OK"], style: NSAlert.Style = .informational) -> Int {
        let a = NSAlert()
        a.alertStyle = style
        a.messageText = title
        a.informativeText = text
        if let m = mono {
            let f = NSTextField(labelWithString: m)
            f.font = .monospacedSystemFont(ofSize: 17, weight: .semibold)
            f.isSelectable = true
            f.sizeToFit()
            a.accessoryView = f
        }
        for b in buttons { a.addButton(withTitle: b) }
        if buttons.count > 1, let last = a.buttons.last { last.keyEquivalent = "\u{1b}" }
        NSApp.activate(ignoringOtherApps: true)
        a.window.level = .floating
        return a.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
    }
}

extension Dialog {
    static func number(_ title: String, _ text: String, value: Int, range: ClosedRange<Int>, button: String) -> Int? {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        let save = a.addButton(withTitle: button)
        a.addButton(withTitle: T(.cancel)).keyEquivalent = "\u{1b}"
        let field = NumberField(range: range) { save.isEnabled = $0 }
        field.stringValue = String(value)
        a.accessoryView = field
        a.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        a.window.level = .floating
        return a.runModal() == .alertFirstButtonReturn ? field.number : nil
    }
}

private final class NumberField: NSTextField {
    private let range: ClosedRange<Int>
    private let changed: (Bool) -> Void

    init(range: ClosedRange<Int>, changed: @escaping (Bool) -> Void) {
        self.range = range
        self.changed = changed
        super.init(frame: NSRect(x: 0, y: 0, width: 110, height: 26))
        font = .monospacedDigitSystemFont(ofSize: 15, weight: .regular)
        alignment = .center
    }

    required init?(coder: NSCoder) { fatalError() }

    var number: Int? { Int(stringValue).flatMap { range.contains($0) ? $0 : nil } }

    override func textDidChange(_ notification: Notification) {
        super.textDidChange(notification)
        let digits = String(stringValue.filter { ("0"..."9").contains($0) }.prefix(String(range.upperBound).count))
        if digits != stringValue { stringValue = digits }
        changed(number != nil)
    }
}

func copyToClipboard(_ s: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(s, forType: .string)
}
