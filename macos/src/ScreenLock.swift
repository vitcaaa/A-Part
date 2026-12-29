import Accelerate
import AppKit

final class ScreenLock {
    static let shared = ScreenLock()

    let wanted = Atomic(false)
    let shown = Atomic(false)
    let windowIDs = Atomic<[CGWindowID]>([])
    let generation = Atomic(0), hiddenGeneration = Atomic(0)

    var onUnlocked: (() -> Void)?
    var onFailed: (() -> Void)?

    private var windows: [NSWindow] = []
    private var panel: LockPanel?
    private var blocker: InputBlocker?
    private let cursor = CursorHider()
    private var timer: Timer?
    private var observer: NSObjectProtocol?
    private var typed = "", wrong = false, fails = 0, cooldownUntil = 0.0

    func set(_ on: Bool) {
        wanted.value = on
        sync()
    }

    func sync() {
        DispatchQueue.main.async { if self.wanted.value { self.show() } else { self.hide() } }
    }

    private func show() {
        guard blocker == nil else { return }
        guard let b = InputBlocker(onKey: { [weak self] in self?.localKey($0) }) else {
            log("screen lock: the event tap was not created")
            wanted.value = false
            onFailed?()
            return
        }
        blocker = b
        cursor.hide()
        buildWindows()
        observer = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.buildWindows()
        }
        timer = commonTimer(0.5) { [weak self] in
            self?.cursor.check()
            self?.refresh()
        }
        log("screen lock on")
    }

    private func hide() {
        guard blocker != nil else { return }
        timer?.invalidate()
        timer = nil
        if let o = observer { NotificationCenter.default.removeObserver(o) }
        observer = nil
        blocker?.stop()
        blocker = nil
        cursor.show()
        closeWindows()
        typed = ""
        wrong = false
        log("screen lock off")
    }

    private func buildWindows() {
        closeWindows()
        for screen in NSScreen.screens {
            let w = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
            w.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
            w.ignoresMouseEvents = true
            if env("APART_TEST_VISIBLE_LOCK") == nil { w.sharingType = .none }
            w.backgroundColor = .black
            w.hasShadow = false
            w.animationBehavior = .none
            let root = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
            root.wantsLayer = true
            root.layer?.contentsGravity = .resizeAspectFill
            root.layer?.contents = ScreenLock.wallpaper(screen)
            w.contentView = root
            if screen == NSScreen.screens.first {
                let p = LockPanel(frame: root.bounds)
                root.addSubview(p)
                panel = p
            }
            w.alphaValue = 0
            w.setFrame(screen.frame, display: true)
            w.orderFrontRegardless()
            windows.append(w)
        }
        refresh()
        windowIDs.value = windows.map { CGWindowID($0.windowNumber) }
        let g = generation.value + 1
        generation.value = g
        reveal(g, deadline: now() + 2)
    }

    private func reveal(_ g: Int, deadline: Double) {
        guard g == generation.value, !windows.isEmpty else { return }
        if hiddenGeneration.value == g || Agent.shared.session == nil || now() > deadline {
            for w in windows { w.alphaValue = 1 }
            shown.value = true
        } else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { self.reveal(g, deadline: deadline) } }
    }

    private func closeWindows() {
        for w in windows { w.orderOut(nil); w.close() }
        windows.removeAll()
        panel = nil
        windowIDs.value = []
        shown.value = false
    }

    private static func wallpaper(_ screen: NSScreen) -> CGImage? {
        let size = screen.frame.size
        guard size.width > 0, size.height > 0,
              let url = NSWorkspace.shared.desktopImageURL(for: screen),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 1600,
                                                                          kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary) else { return nil }
        let w = 512, h = max(64, Int((512 * size.height / size.width).rounded()))
        guard let small = canvas(w, h), let blurred = canvas(w, h), let out = canvas(Int(size.width), Int(size.height)),
              let from = small.data, let to = blurred.data else { return nil }
        let k = max(CGFloat(w) / CGFloat(image.width), CGFloat(h) / CGFloat(image.height))
        let fill = CGSize(width: CGFloat(image.width) * k, height: CGFloat(image.height) * k)
        small.draw(image, in: CGRect(x: (CGFloat(w) - fill.width) / 2, y: (CGFloat(h) - fill.height) / 2, width: fill.width, height: fill.height))

        var a = vImage_Buffer(data: from, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: small.bytesPerRow)
        var b = vImage_Buffer(data: to, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: blurred.bytesPerRow)
        for _ in 0..<3 {
            guard vImageBoxConvolve_ARGB8888(&a, &b, nil, 0, 0, 19, 19, nil, vImage_Flags(kvImageEdgeExtend)) == kvImageNoError else { return nil }
            swap(&a, &b)
        }
        guard let soft = blurred.makeImage() else { return nil }
        let all = CGRect(x: 0, y: 0, width: out.width, height: out.height)
        out.draw(soft, in: all)
        out.setFillColor(red: 0, green: 0, blue: 0, alpha: 0.3)
        out.fill(all)
        return out.makeImage()
    }

    private static func canvas(_ w: Int, _ h: Int) -> CGContext? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                          bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        c?.interpolationQuality = .high
        return c
    }

    private var cooldown: Bool { now() < cooldownUntil }

    private func refresh() {
        var hint = T(.lockHint), alert = false
        if cooldown { hint = T(.lockTooMany, String(Int((cooldownUntil - now()).rounded(.up)))); alert = true }
        else if wrong { hint = T(.lockWrong); alert = true }
        panel?.update(typed: typed, placeholder: T(cooldown ? .lockUnavailable : .lockPlaceholder), hint: hint, alert: alert)
    }

    private func localKey(_ code: CGKeyCode) {
        guard blocker != nil else { return }
        defer { refresh() }
        if cooldown { return }
        if let c = InputInjector.codeCharacters[code] {
            wrong = false
            if typed.count < 40 { typed.append(c) }
            if typed.count == Config.shared.normalizedCode.count { tryCode() }
        } else if code == 51 { typed = String(typed.dropLast()); wrong = false }
        else if code == 53 { typed = ""; wrong = false }
        else if code == 36 || code == 76 { tryCode() }
    }

    private func tryCode() {
        guard !typed.isEmpty else { return }
        let got = typed, want = Config.shared.normalizedCode
        typed = ""
        if want.count >= Config.minCode && fixedTimeEquals(got, want) {
            fails = 0
            log("screen lock: released with the code on this computer")
            wanted.value = false
            hide()
            onUnlocked?()
            return
        }
        fails += 1
        log("screen lock: wrong code on this computer (\(fails))")
        wrong = fails % 5 != 0
        if !wrong { cooldownUntil = now() + 30 * Double(fails / 5) }
    }
}

private final class LockPanel: NSView {
    private let code = NSTextField(labelWithString: ""), hint = NSTextField(labelWithString: "")
    private let time = NSTextField(labelWithString: ""), date = NSTextField(labelWithString: "")
    private let timeFormat = DateFormatter(), dateFormat = DateFormatter()

    override init(frame: NSRect) {
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
        for f in [timeFormat, dateFormat] { f.locale = Locale(identifier: UiLang.current.rawValue) }
        timeFormat.setLocalizedDateFormatFromTemplate("jmm")
        dateFormat.setLocalizedDateFormatFromTemplate("EEEEdMMMM")

        style(date, 24, .semibold, 0.9)
        style(time, 96, .bold, 1)
        let clock = stack([date, time], spacing: -4)

        let icon = NSImageView(image: NSImage(systemSymbolName: "lock.fill", accessibilityDescription: nil)!
            .withSymbolConfiguration(.init(pointSize: 34, weight: .semibold))!)
        icon.contentTintColor = .white
        let title = NSTextField(labelWithString: T(.lockTitle)), subtitle = NSTextField(labelWithString: T(.lockSubtitle))
        style(title, 24, .semibold, 1)
        style(subtitle, 14, .regular, 0.85)
        style(hint, 13, .regular, 0.75)
        style(code, 14, .regular, 1)

        let field = glassCapsule(code)
        let main = stack([icon, title, subtitle, field, hint], spacing: 10)
        main.setCustomSpacing(22, after: subtitle)
        addSubview(clock)
        addSubview(main)
        NSLayoutConstraint.activate([
            field.widthAnchor.constraint(equalToConstant: 280), field.heightAnchor.constraint(equalToConstant: 40),
            clock.centerXAnchor.constraint(equalTo: centerXAnchor), clock.topAnchor.constraint(equalTo: topAnchor, constant: max(40, frame.height * 0.09)),
            main.centerXAnchor.constraint(equalTo: centerXAnchor), main.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -max(40, frame.height * 0.12)),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    private func style(_ l: NSTextField, _ size: CGFloat, _ weight: NSFont.Weight, _ alpha: CGFloat) {
        l.font = .systemFont(ofSize: size, weight: weight)
        l.textColor = NSColor(white: 1, alpha: alpha)
        l.alignment = .center
        l.translatesAutoresizingMaskIntoConstraints = false
    }

    private func stack(_ views: [NSView], spacing: CGFloat) -> NSStackView {
        let s = NSStackView(views: views)
        s.orientation = .vertical
        s.alignment = .centerX
        s.spacing = spacing
        s.translatesAutoresizingMaskIntoConstraints = false
        return s
    }

    private func glassCapsule(_ label: NSTextField) -> NSView {
        let inner = NSView()
        inner.addSubview(label)
        NSLayoutConstraint.activate([label.centerXAnchor.constraint(equalTo: inner.centerXAnchor), label.centerYAnchor.constraint(equalTo: inner.centerYAnchor)])
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .withinWindow
        v.state = .active
        v.appearance = NSAppearance(named: .vibrantDark)
        v.wantsLayer = true
        v.layer?.cornerRadius = 20
        v.layer?.masksToBounds = true
        v.translatesAutoresizingMaskIntoConstraints = false
        inner.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(inner)
        NSLayoutConstraint.activate([inner.leadingAnchor.constraint(equalTo: v.leadingAnchor), inner.trailingAnchor.constraint(equalTo: v.trailingAnchor),
                                     inner.topAnchor.constraint(equalTo: v.topAnchor), inner.bottomAnchor.constraint(equalTo: v.bottomAnchor)])
        return v
    }

    func update(typed: String, placeholder: String, hint text: String, alert: Bool) {
        code.stringValue = typed.isEmpty ? placeholder : typed.enumerated().map { ($0 > 0 && $0 % 5 == 0 ? "-" : "") + String($1) }.joined()
        code.font = typed.isEmpty ? .systemFont(ofSize: 14) : .monospacedSystemFont(ofSize: typed.count > 20 ? 9 : typed.count > 12 ? 13 : 18, weight: .semibold)
        code.textColor = NSColor(white: 1, alpha: typed.isEmpty ? 0.65 : 1)
        hint.stringValue = text
        hint.textColor = alert ? NSColor(red: 1, green: 0.7, blue: 0.7, alpha: 1) : NSColor(white: 1, alpha: 0.75)
        let d = Date()
        time.stringValue = timeFormat.string(from: d)
        let s = dateFormat.string(from: d)
        date.stringValue = s.prefix(1).uppercased() + s.dropFirst()
    }
}

private final class CursorHider {
    private var count = 0

    private static func symbol<T>(_ name: String, _ type: T.Type) -> T? {
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), name).map { unsafeBitCast($0, to: type) }
    }
    private typealias Get = @convention(c) () -> Int32
    private typealias SetProperty = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
    private static let isVisible = symbol("CGCursorIsVisible", Get.self)
    private static let allowed: Void = {
        guard let connection = symbol("_CGSDefaultConnection", Get.self),
              let set = symbol("CGSSetConnectionProperty", SetProperty.self) else { return }
        _ = set(connection(), connection(), "SetsCursorInBackground" as CFString, kCFBooleanTrue!)
    }()

    func hide() {
        _ = CursorHider.allowed
        if CGDisplayHideCursor(CGMainDisplayID()) == .success { count += 1 }
    }

    func check() { if count > 0, count < 100, let v = CursorHider.isVisible, v() != 0 { hide() } }

    func show() {
        while count > 0 { CGDisplayShowCursor(CGMainDisplayID()); count -= 1 }
    }
}

private final class InputBlocker {
    private let onKey: (CGKeyCode) -> Void
    private var tap: CFMachPort?
    private var loop: CFRunLoop?
    private var held: Set<CGKeyCode>

    init?(onKey: @escaping (CGKeyCode) -> Void) {
        self.onKey = onKey
        InputInjector.shared.pinned.value = InputInjector.shared.position
        held = Set((0..<128).map { CGKeyCode($0) }.filter { CGEventSource.keyState(.hidSystemState, key: $0) })
        let callback: CGEventTapCallBack = { _, type, event, me in
            guard let me = me else { return Unmanaged.passUnretained(event) }
            return Unmanaged<InputBlocker>.fromOpaque(me).takeUnretainedValue().handle(type, event)
        }
        guard let t = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: ~0,
                                        callback: callback, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return nil }
        tap = t
        InputInjector.shared.locked.value = true
        let ready = DispatchSemaphore(value: 0)
        startThread("apart.lock") { [self] in
            loop = CFRunLoopGetCurrent()
            CFRunLoopAddSource(loop, CFMachPortCreateRunLoopSource(nil, t, 0), .commonModes)
            CGEvent.tapEnable(tap: t, enable: true)
            ready.signal()
            CFRunLoopRun()
            withExtendedLifetime(self) {}
        }
        ready.wait()
    }

    func stop() {
        guard let t = tap else { return }
        tap = nil
        InputInjector.shared.locked.value = false
        CGEvent.tapEnable(tap: t, enable: false)
        CFMachPortInvalidate(t)
        if let l = loop { CFRunLoopStop(l) }
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let t = tap { CGEvent.tapEnable(tap: t, enable: true) }
            return nil
        }
        if event.getIntegerValueField(.eventSourceUserData) == kInputTag { return Unmanaged.passUnretained(event) }
        if [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged].contains(type) {
            CGWarpMouseCursorPosition(InputInjector.shared.pinned.value)
            return nil
        }
        if type == .keyDown || type == .keyUp || type == .flagsChanged {
            let code = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
            if type != .keyDown && held.remove(code) != nil { return Unmanaged.passUnretained(event) }
            if type == .keyDown && !held.contains(code) { DispatchQueue.main.async { self.onKey(code) } }
        }
        return nil
    }
}
