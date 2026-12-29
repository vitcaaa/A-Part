import AppKit
import UserNotifications

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate, UNUserNotificationCenterDelegate {
    private var item: NSStatusItem!
    private let headless = env("APART_HEADLESS") != nil

    func applicationDidFinishLaunching(_ n: Notification) {
        if !headless, let id = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: id).contains(where: { $0 != .current && !$0.isTerminated }) {
            NSApp.terminate(nil)
            return
        }
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "remote access")

        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = App.slash()
        item.button?.setAccessibilityLabel("A/Part")
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu

        NSApp.servicesProvider = self
        NSUpdateDynamicServices()
        Agent.shared.onEvent = { [weak self] in self?.handle($0) }
        if headless { Agent.shared.start(); return }

        UNUserNotificationCenter.current().delegate = self
        let first = Config.shared.language == nil
        if first {
            chooseLanguage()
            LoginItem.set(true)
        } else if LoginItem.enabled { LoginItem.set(true) }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }
        Agent.shared.start()
        if first { showCode(T(.installedTitle)) }
        if !Permissions.all { Permissions.show() }
    }

    private var activity: NSObjectProtocol?

    static func slash() -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { _ in
            let k = 15.0 / 780, dx = 114 * k, dy = 314 * k
            let p = NSBezierPath()
            p.move(to: NSPoint(x: 9 - dx, y: 9 - dy))
            p.line(to: NSPoint(x: 9 + dx, y: 9 + dy))
            p.lineWidth = 152 * k
            p.lineCapStyle = .round
            NSColor.black.setStroke()
            p.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ action: Selector?, enabled: Bool = true) {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
            i.target = self
            i.isEnabled = enabled && action != nil
            menu.addItem(i)
        }
        let s = Agent.shared.session
        add(s.map { T(.trayConnected, $0.device, $0.since) } ?? T(.trayWaiting, String(Config.shared.port)), nil)
        menu.addItem(.separator())
        if !Permissions.all {
            add(T(.trayPermissions), #selector(permissions))
            menu.items.last?.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
            menu.addItem(.separator())
        }
        add(T(.trayCode), #selector(code))
        add(T(.trayWol), #selector(wol))
        menu.addItem(.separator())
        add(T(.traySend), #selector(sendFiles), enabled: s != nil)
        add(T(.trayKick), #selector(kick), enabled: s != nil)
        add(T(.trayNewCode), #selector(newCode))
        add(T(.trayPort), #selector(port))
        add(T(.trayForbidLock), #selector(forbidLock))
        menu.items.last?.state = Config.shared.lockAllowed ? .off : .on
        menu.addItem(.separator())
        add(T(.trayLogin), #selector(login))
        menu.items.last?.state = LoginItem.enabled ? .on : .off
        let languages = NSMenu()
        for l in Lang.allCases {
            let i = NSMenuItem(title: l.title, action: #selector(language(_:)), keyEquivalent: "")
            i.target = self
            i.representedObject = l.rawValue
            i.state = l == UiLang.current ? .on : .off
            languages.addItem(i)
        }
        let li = NSMenuItem(title: T(.trayLanguage), action: nil, keyEquivalent: "")
        li.submenu = languages
        menu.addItem(li)
        menu.addItem(.separator())
        add(T(.trayUninstall), #selector(uninstall))
        add(T(.trayQuit), #selector(quit))
    }

    @objc private func permissions() { Permissions.request(); Permissions.show() }
    @objc private func code() { showCode(T(.codeTitle)) }
    @objc private func kick() { DispatchQueue.global().async { Agent.shared.kick() } }
    @objc private func login() { LoginItem.set(!LoginItem.enabled) }
    @objc private func forbidLock() { let on = !Config.shared.lockAllowed; DispatchQueue.global().async { Agent.shared.allowLock(on) } }
    @objc private func quit() {
        DispatchQueue.global().async {
            Agent.shared.kick(.byeQuit)
            Thread.sleep(forTimeInterval: 0.2)
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }

    @objc private func language(_ i: NSMenuItem) {
        if let l = Lang(rawValue: i.representedObject as? String ?? "") { UiLang.set(l) }
    }

    private func showCode(_ title: String) {
        copyToClipboard(Config.shared.code)
        Dialog.run(title, T(.codeText, String(Config.shared.port), networkAdapters().first?.ip ?? "—"), mono: Config.shared.code)
    }

    private func chooseLanguage() {
        let list = [Lang.system] + Lang.allCases.filter { $0 != Lang.system }
        let n = Dialog.run(T(.chooseLanguage), list.map { T($0, .chooseLanguage) }.dropFirst().joined(separator: "\n"), buttons: list.map(\.title))
        UiLang.set(list[max(0, min(n, list.count - 1))])
    }

    @objc private func wol() {
        let nics = networkAdapters()
        let list = nics.map { "• \($0.name)\n   MAC \($0.mac), IP \($0.ip.isEmpty ? "—" : $0.ip)\($0.wired ? "" : T(.wolWifi))" }.joined(separator: "\n")
        Dialog.run(T(.wolTitle), (list.isEmpty ? T(.wolNone) : list) + "\n\n" + T(.wolText, nics.first?.ip ?? "—", String(Config.shared.port)))
    }

    @objc private func newCode() {
        guard Dialog.run(T(.newCodeAskTitle), T(.newCodeAsk), buttons: [T(.newCodeChange), T(.cancel)], style: .warning) == 0 else { return }
        guard Agent.shared.changeCode() else { Dialog.run(T(.newCodeFailed), "", style: .warning); return }
        copyToClipboard(Config.shared.code)
        Dialog.run(T(.newCodeTitle), T(.newCodeText), mono: Config.shared.code)
    }

    @objc private func port() {
        var value = Config.shared.port
        while let p = Dialog.number(T(.portTitle), T(.portText, "1", String(kMaxPort), String(kDefaultPort)) + "\n\n" + T(.portNote),
                                    value: value, range: 1...kMaxPort, button: T(.portSave)), p != Config.shared.port {
            switch Agent.shared.changePort(p) {
            case .done: Dialog.run(T(.portDone, String(p)), T(.portNote)); return
            case .failed: Dialog.run(T(.portFailed), "", style: .warning); return
            case .busy:
                Dialog.run(T(.portBusyTitle, String(p)), T(.portBusy), style: .warning)
                value = p
            }
        }
    }

    @objc private func sendFiles() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.canChooseDirectories = false
        NSApp.activate(ignoringOtherApps: true)
        if p.runModal() == .OK { Agent.shared.send(p.urls) }
    }

    @objc func sendToPhone(_ board: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>?) {
        Agent.shared.send(board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? [])
    }

    func application(_ application: NSApplication, open urls: [URL]) { Agent.shared.send(urls.filter(\.isFileURL)) }

    static func restart() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 1; exec /usr/bin/open \"$0\"", Bundle.main.bundlePath]
        try? p.run()
        NSApp.terminate(nil)
    }

    @objc private func uninstall() {
        guard Dialog.run(T(.uninstallAskTitle), T(.uninstallAsk), buttons: [T(.uninstallDo), T(.cancel)], style: .warning) == 0 else { return }
        Agent.shared.kick()
        LoginItem.set(false)
        for service in ["ScreenCapture", "Accessibility", "AppleEvents"] {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            p.arguments = ["reset", service, Bundle.main.bundleIdentifier ?? "com.apart.mac"]
            try? p.run()
            p.waitUntilExit()
        }
        try? FileManager.default.removeItem(at: Paths.data)
        NSWorkspace.shared.recycle([Bundle.main.bundleURL]) { _, _ in DispatchQueue.main.async { exit(0) } }
    }

    private func handle(_ e: Agent.Event) {
        switch e {
        case .connected(let device, let ip): notify(T(.noteConnected, device, ip))
        case .disconnected: notify(T(.noteDisconnected))
        case .uploaded(let name): notify(T(.noteFile, name))
        case .fileFailed(let name, let why):
            if !headless { Dialog.run(T(.sendFailedTitle, name), why, style: .warning) }
        }
    }

    private func notify(_ text: String) {
        guard !headless else { return }
        let c = UNMutableNotificationContent()
        c.title = "A/Part"
        c.body = text
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner])
    }
}
