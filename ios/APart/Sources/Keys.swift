import UIKit

enum VK {
    static let back: UInt16 = 0x08, tab: UInt16 = 0x09, enter: UInt16 = 0x0D, shift: UInt16 = 0x10,
               ctrl: UInt16 = 0x11, alt: UInt16 = 0x12, esc: UInt16 = 0x1B, space: UInt16 = 0x20,
               pgUp: UInt16 = 0x21, pgDn: UInt16 = 0x22, end: UInt16 = 0x23, home: UInt16 = 0x24,
               left: UInt16 = 0x25, up: UInt16 = 0x26, right: UInt16 = 0x27, down: UInt16 = 0x28,
               prtSc: UInt16 = 0x2C, ins: UInt16 = 0x2D, del: UInt16 = 0x2E, win: UInt16 = 0x5B,
               f1: UInt16 = 0x70

    static func f(_ n: Int) -> UInt16 { f1 + UInt16(n - 1) }

    private static let punct: [Character: UInt16] = [
        " ": 0x20, "-": 0xBD, "=": 0xBB, "[": 0xDB, "]": 0xDD, ";": 0xBA, "'": 0xDE,
        ",": 0xBC, ".": 0xBE, "/": 0xBF, "\\": 0xDC, "`": 0xC0, "\n": 0x0D,
    ]
    private static let cyr: [Character: Character] = {
        let ru = Array("йцукенгшщзхъфывапролджэячсмитьбюё")
        let en = Array("qwertyuiop[]asdfghjkl;'zxcvbnm,.`")
        return Dictionary(uniqueKeysWithValues: zip(ru, en))
    }()

    static func forChar(_ c: Character) -> UInt16? {
        let lower = c.lowercased().first ?? c
        let base = cyr[lower] ?? lower
        if let a = base.asciiValue {
            if (97...122).contains(a) { return UInt16(a - 32) }
            if (48...57).contains(a) { return UInt16(a) }
        }
        return punct[base]
    }

    static func fromHID(_ usage: Int) -> UInt16? {
        switch usage {
        case 0x04...0x1D: return UInt16(0x41 + usage - 0x04)
        case 0x1E...0x26: return UInt16(0x31 + usage - 0x1E)
        case 0x27: return 0x30
        case 0x3A...0x45: return UInt16(0x70 + usage - 0x3A)
        default: break
        }
        let map: [Int: UInt16] = [
            0x28: 0x0D, 0x29: 0x1B, 0x2A: 0x08, 0x2B: 0x09, 0x2C: 0x20, 0x2D: 0xBD, 0x2E: 0xBB,
            0x2F: 0xDB, 0x30: 0xDD, 0x31: 0xDC, 0x33: 0xBA, 0x34: 0xDE, 0x35: 0xC0, 0x36: 0xBC,
            0x37: 0xBE, 0x38: 0xBF, 0x39: 0x14, 0x46: 0x2C, 0x47: 0x91, 0x48: 0x13, 0x49: 0x2D,
            0x4A: 0x24, 0x4B: 0x21, 0x4C: 0x2E, 0x4D: 0x23, 0x4E: 0x22, 0x4F: 0x27, 0x50: 0x25,
            0x51: 0x28, 0x52: 0x26, 0x64: 0xE2,
            0xE0: 0xA2, 0xE1: 0xA0, 0xE2: 0xA4, 0xE3: 0x5B, 0xE4: 0xA3, 0xE5: 0xA1, 0xE6: 0xA5, 0xE7: 0x5C,
        ]
        return map[usage]
    }
}

final class KeyInputView: UIView, UIKeyInput {
    var onText: (@MainActor (String) -> Void)?
    var onBackspace: (@MainActor () -> Void)?
    var onHardwareKey: (@MainActor (UInt16, Bool) -> Void)?

    override var canBecomeFirstResponder: Bool { true }
    var hasText: Bool { true }
    func insertText(_ text: String) { onText?(text) }
    func deleteBackward() { onBackspace?() }

    var autocorrectionType: UITextAutocorrectionType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var spellCheckingType: UITextSpellCheckingType = .no
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no
    var smartInsertDeleteType: UITextSmartInsertDeleteType = .no
    var inlinePredictionType: UITextInlinePredictionType = .no
    var keyboardType: UIKeyboardType = .default
    var keyboardAppearance: UIKeyboardAppearance = .dark
    var returnKeyType: UIReturnKeyType = .default

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if !forward(presses, down: true) { super.pressesBegan(presses, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if !forward(presses, down: false) { super.pressesEnded(presses, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if !forward(presses, down: false) { super.pressesCancelled(presses, with: event) }
    }

    private func forward(_ presses: Set<UIPress>, down: Bool) -> Bool {
        var handled = false
        for p in presses {
            if let k = p.key, let vk = VK.fromHID(k.keyCode.rawValue) {
                onHardwareKey?(vk, down)
                handled = true
            }
        }
        return handled
    }
}
