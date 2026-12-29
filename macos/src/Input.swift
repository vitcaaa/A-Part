import AppKit
import IOKit
import IOKit.hidsystem

let kInputTag: Int64 = 0x4150_5254

final class InputInjector {
    static let shared = InputInjector()

    private let queue = DispatchQueue(label: "apart.input", qos: .userInteractive)
    private let source: CGEventSource? = {
        let s = CGEventSource(stateID: .hidSystemState)
        s?.localEventsSuppressionInterval = 0
        s?.userData = kInputTag
        return s
    }()

    let pinned = Atomic(CGPoint.zero)
    let locked = Atomic(false)
    private let movedAt = Atomic(0.0)

    private var modifiers = Set<CGKeyCode>()
    private var keys = Set<CGKeyCode>()
    private var buttons = Set<Int>()
    private var commandTab = false
    private var lastClick = (at: 0.0, button: -1, point: CGPoint.zero, count: 0)
    private var scroll = CGPoint.zero

    func post(_ action: @escaping (InputInjector) -> Void) { queue.async { action(self) } }

    private func emit(_ e: CGEvent?) {
        guard let e = e else { return }
        e.setIntegerValueField(.eventSourceUserData, value: kInputTag)
        e.post(tap: .cghidEventTap)
    }

    var position: CGPoint {
        let aim = pinned.value
        if locked.value || now() - movedAt.value < 0.25 { return aim }
        let real = CGEvent(source: nil)?.location ?? .zero
        return abs(real.x - aim.x) < 1.5 && abs(real.y - aim.y) < 1.5 ? aim : real
    }

    func move(to p: CGPoint) {
        let old = position
        pinned.value = p
        movedAt.value = now()
        let type: CGEventType, button: CGMouseButton
        if buttons.contains(0) { type = .leftMouseDragged; button = .left }
        else if buttons.contains(1) { type = .rightMouseDragged; button = .right }
        else if buttons.contains(2) { type = .otherMouseDragged; button = .center }
        else { type = .mouseMoved; button = .left }
        let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: button)
        e?.setIntegerValueField(.mouseEventDeltaX, value: Int64((p.x - old.x).rounded()))
        e?.setIntegerValueField(.mouseEventDeltaY, value: Int64((p.y - old.y).rounded()))
        if !buttons.isEmpty { e?.setIntegerValueField(.mouseEventClickState, value: Int64(max(1, lastClick.count))) }
        e?.flags = flags
        emit(e)
    }

    func move(dx: Double, dy: Double, in b: CGRect) {
        let p = position
        move(to: CGPoint(x: min(max(p.x + dx, b.minX), b.maxX - 1), y: min(max(p.y + dy, b.minY), b.maxY - 1)))
    }

    func button(_ raw: Int, down: Bool) {
        let b = raw == 1 || raw == 2 ? raw : 0
        guard down != buttons.contains(b) else { return }
        let p = position
        if down {
            let near = abs(p.x - lastClick.point.x) < 5 && abs(p.y - lastClick.point.y) < 5
            let again = lastClick.button == b && near && now() - lastClick.at < NSEvent.doubleClickInterval
            lastClick = (now(), b, p, again ? lastClick.count + 1 : 1)
            buttons.insert(b)
        } else {
            buttons.remove(b)
        }
        let types: [(CGEventType, CGEventType, CGMouseButton)] = [(.leftMouseDown, .leftMouseUp, .left), (.rightMouseDown, .rightMouseUp, .right),
                                                                  (.otherMouseDown, .otherMouseUp, .center)]
        let e = CGEvent(mouseEventSource: source, mouseType: down ? types[b].0 : types[b].1, mouseCursorPosition: p, mouseButton: types[b].2)
        e?.setIntegerValueField(.mouseEventClickState, value: Int64(lastClick.count))
        e?.flags = flags
        emit(e)
    }

    func wheel(dy: Int, dx: Int) {
        scroll.y += Double(dy) / 3
        scroll.x -= Double(dx) / 3
        let y = scroll.y.rounded(.towardZero), x = scroll.x.rounded(.towardZero)
        guard x != 0 || y != 0 else { return }
        scroll.y -= y
        scroll.x -= x
        let e = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: Int32(y), wheel2: Int32(x), wheel3: 0)
        e?.flags = flags
        emit(e)
    }

    private static let modifierFlags: [CGKeyCode: CGEventFlags] = [
        55: .maskCommand, 54: .maskCommand, 56: .maskShift, 60: .maskShift, 58: .maskAlternate, 61: .maskAlternate, 59: .maskControl, 62: .maskControl,
    ]

    private var flags: CGEventFlags {
        var f = CGEventSource.flagsState(.hidSystemState).intersection(.maskAlphaShift)
        for m in modifiers { f.formUnion(InputInjector.modifierFlags[m]!) }
        return f
    }

    private func rawKey(_ code: CGKeyCode, down: Bool, extra: CGEventFlags = []) {
        let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
        var f = flags.union(extra)
        switch code {
        case 123...126: f.formUnion([.maskNumericPad, .maskSecondaryFn])
        case 114, 115, 116, 117, 119, 121, 122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111: f.formUnion(.maskSecondaryFn)
        default: break
        }
        e?.flags = f
        if down && keys.contains(code) { e?.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
        emit(e)
    }

    func key(vk: UInt16, down: Bool) {
        if vk == 0x2C { if down { chord([55, 56], 20) }; return }
        if vk == 0x14 { if down { toggleCapsLock() }; return }
        guard let code = InputInjector.keyCodes[vk] else { return }
        if InputInjector.modifierFlags[code] != nil {
            if down { modifiers.insert(code) } else { modifiers.remove(code) }
            rawKey(code, down: down)
            if !down && commandTab && !modifiers.contains(58) && !modifiers.contains(61) {
                commandTab = false
                modifiers.remove(55)
                rawKey(55, down: false)
            }
            return
        }
        if code == 48 && down && !commandTab && modifiers.isSubset(of: [58, 61]) && !modifiers.isEmpty {
            commandTab = true
            modifiers.insert(55)
            rawKey(55, down: true)
        }
        rawKey(code, down: down)
        if down { keys.insert(code) } else { keys.remove(code) }
    }

    func chord(_ mods: [CGKeyCode], _ code: CGKeyCode) {
        for m in mods { modifiers.insert(m); rawKey(m, down: true); usleep(15_000) }
        rawKey(code, down: true)
        usleep(40_000)
        rawKey(code, down: false)
        usleep(15_000)
        for m in mods.reversed() { modifiers.remove(m); rawKey(m, down: false) }
    }

    func forceQuitWindow() { chord([55, 58], 53) }
    func lockMac() { chord([59, 55], 12) }

    func type(_ text: String) {
        for ch in text {
            switch ch {
            case "\r": continue
            case "\n", "\r\n": rawKey(36, down: true); rawKey(36, down: false)
            case "\t": rawKey(48, down: true); rawKey(48, down: false)
            default:
                let units = Array(String(ch).utf16)
                for down in [true, false] {
                    let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                    e?.flags = []
                    e?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                    emit(e)
                }
            }
        }
    }

    private func toggleCapsLock() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(kIOHIDSystemClass))
        guard service != 0 else { return }
        defer { IOObjectRelease(service) }
        var port: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, UInt32(kIOHIDParamConnectType), &port) == KERN_SUCCESS else { return }
        defer { IOServiceClose(port) }
        var on = false
        IOHIDGetModifierLockState(port, Int32(kIOHIDCapsLockState), &on)
        IOHIDSetModifierLockState(port, Int32(kIOHIDCapsLockState), !on)
    }

    func releaseAll() {
        for b in buttons { button(b, down: false) }
        for k in keys { rawKey(k, down: false) }
        keys.removeAll()
        for m in modifiers { modifiers.remove(m); rawKey(m, down: false) }
        commandTab = false
    }

    static let keyCodes: [UInt16: CGKeyCode] = {
        var m: [UInt16: CGKeyCode] = [
            0x08: 51, 0x09: 48, 0x0D: 36, 0x1B: 53, 0x20: 49, 0x21: 116, 0x22: 121, 0x23: 119, 0x24: 115,
            0x25: 123, 0x26: 126, 0x27: 124, 0x28: 125, 0x2D: 114, 0x2E: 117,
            0x10: 56, 0xA0: 56, 0xA1: 60, 0x11: 59, 0xA2: 59, 0xA3: 62, 0x12: 58, 0xA4: 58, 0xA5: 61, 0x5B: 55, 0x5C: 54,
            0xBD: 27, 0xBB: 24, 0xDB: 33, 0xDD: 30, 0xDC: 42, 0xBA: 41, 0xDE: 39, 0xC0: 50, 0xBC: 43, 0xBE: 47, 0xBF: 44, 0xE2: 10,
        ]
        let letters: [CGKeyCode] = [0, 11, 8, 2, 14, 3, 5, 4, 34, 38, 40, 37, 46, 45, 31, 35, 12, 15, 1, 17, 32, 9, 13, 7, 16, 6]
        for (i, c) in letters.enumerated() { m[UInt16(0x41 + i)] = c }
        let digits: [CGKeyCode] = [29, 18, 19, 20, 21, 23, 22, 26, 28, 25]
        for (i, c) in digits.enumerated() { m[UInt16(0x30 + i)] = c }
        let pad: [CGKeyCode] = [82, 83, 84, 85, 86, 87, 88, 89, 91, 92]
        for (i, c) in pad.enumerated() { m[UInt16(0x60 + i)] = c }
        let f: [CGKeyCode] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]
        for (i, c) in f.enumerated() { m[UInt16(0x70 + i)] = c }
        return m
    }()

    static let codeCharacters: [CGKeyCode: Character] = {
        var m: [CGKeyCode: Character] = [:]
        for (vk, code) in keyCodes {
            if (0x30...0x39).contains(vk) || (0x41...0x5A).contains(vk) { m[code] = Character(UnicodeScalar(UInt8(vk))) }
            if (0x60...0x69).contains(vk) { m[code] = Character(UnicodeScalar(UInt8(vk - 0x30))) }
        }
        return m
    }()
}
