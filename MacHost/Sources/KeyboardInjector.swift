import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// Types on this Mac for the tablet. Main thread only.
/// Never logs what is typed: it can be a password.
final class KeyboardInjector {
    private let source: CGEventSource?
    private let post: (CGEvent) -> Void
    private var heldKeys: Set<UInt16> = []
    private var heldModifiers: KeyModifiers = []

    /// One event carries at most this many UTF-16 units reliably.
    static let maxUnitsPerEvent = 20

    init(source: CGEventSource?, post: @escaping (CGEvent) -> Void = { $0.post(tap: .cghidEventTap) }) {
        self.source = source
        self.post = post
    }

    func handle(_ input: TypingInput) {
        switch input {
        case .text(let text): type(text)
        case .key(let key, let modifiers, let action): press(key, modifiers, action)
        }
    }

    /// The tablet is gone: nothing may stay pressed.
    func releaseAll() {
        for code in heldKeys { postKey(code, down: false, modifiers: heldModifiers) }
        heldKeys.removeAll()
        setModifiers([])
    }

    // MARK: - Text

    /// Sent as characters, not as keys, so it does not depend on the Mac's layout.
    private func type(_ text: String) {
        for piece in Self.pieces(of: text) {
            switch piece {
            case "\n": tap(SpecialKey.enter.keyCode, modifiers: [])
            case "\t": tap(SpecialKey.tab.keyCode, modifiers: [])
            default: postText(piece)
            }
        }
    }

    /// Splits at line breaks and tabs, which are keys, and into what fits one
    /// event, never inside a character.
    static func pieces(of text: String) -> [String] {
        var result: [String] = []
        var run = ""
        func flush() {
            if !run.isEmpty { result.append(run) }
            run = ""
        }
        for character in text {
            if character.isNewline || character == "\t" {
                flush()
                result.append(character == "\t" ? "\t" : "\n")
                continue
            }
            if run.utf16.count + character.utf16.count > maxUnitsPerEvent { flush() }
            run.append(character)
        }
        flush()
        return result
    }

    private func postText(_ text: String) {
        let units = Array(text.utf16)
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) else { return }
            event.flags = []
            event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            post(event)
        }
    }

    // MARK: - Keys

    private func press(_ key: UInt8, _ modifiers: KeyModifiers, _ action: KeyAction) {
        let special = SpecialKey(rawValue: key)
        if let modifier = special?.modifier {
            switch action {
            case .down: setModifiers(heldModifiers.union(modifier))
            case .up: setModifiers(heldModifiers.subtracting(modifier))
            case .tap: break
            }
            return
        }

        var modifiers = modifiers
        let code: UInt16
        if let special = special {
            code = special.keyCode
        } else if let found = Self.keyCode(for: Character(UnicodeScalar(key)), command: modifiers.contains(.command)) {
            code = found.code
            if found.shift { modifiers.insert(.shift) }
        } else {
            return
        }

        switch action {
        case .down:
            heldKeys.insert(code)
            postKey(code, down: true, modifiers: heldModifiers.union(modifiers))
        case .up:
            heldKeys.remove(code)
            postKey(code, down: false, modifiers: heldModifiers.union(modifiers))
        case .tap:
            tap(code, modifiers: modifiers)
        }
    }

    /// With the modifiers really going down and up around the key: Cmd+Tab
    /// switches only once Cmd is let go.
    private func tap(_ code: UInt16, modifiers: KeyModifiers) {
        let before = heldModifiers
        setModifiers(before.union(modifiers))
        postKey(code, down: true, modifiers: heldModifiers)
        postKey(code, down: false, modifiers: heldModifiers)
        setModifiers(before)
    }

    private func setModifiers(_ wanted: KeyModifiers) {
        for key in [SpecialKey.control, .option, .shift, .command] {
            guard let modifier = key.modifier else { continue }
            let down = wanted.contains(modifier)
            guard down != heldModifiers.contains(modifier) else { continue }
            if down { heldModifiers.insert(modifier) } else { heldModifiers.remove(modifier) }
            postKey(key.keyCode, down: down, modifiers: heldModifiers)
        }
    }

    private func postKey(_ code: UInt16, down: Bool, modifiers: KeyModifiers) {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { return }
        // Exactly these, and nothing of what a new event starts with: macOS would
        // add the last key's flags again. After an arrow key, which has Fn, Cmd+V
        // would arrive as Fn+Cmd+V and do nothing.
        event.flags = Self.ownFlags(code).union(Self.flags(modifiers))
        post(event)
    }

    /// What a Mac keyboard reports with the key itself.
    static func ownFlags(_ code: UInt16) -> CGEventFlags {
        switch Int(code) {
        case kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow:
            return [.maskSecondaryFn, .maskNumericPad]
        case kVK_Home, kVK_End, kVK_PageUp, kVK_PageDown, kVK_ForwardDelete,
             kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6,
             kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12:
            return .maskSecondaryFn
        default:
            return []
        }
    }

    static func flags(_ modifiers: KeyModifiers) -> CGEventFlags {
        var flags: CGEventFlags = []
        if modifiers.contains(.shift) { flags.insert(.maskShift) }
        if modifiers.contains(.control) { flags.insert(.maskControl) }
        if modifiers.contains(.option) { flags.insert(.maskAlternate) }
        if modifiers.contains(.command) { flags.insert(.maskCommand) }
        return flags
    }

    // MARK: - Layout

    /// Where a character sits on the Mac's current layout, for shortcuts.
    /// Some layouts differ while Cmd is held, so that counts first for Cmd shortcuts.
    static func keyCode(for character: Character, command: Bool = false) -> (code: UInt16, shift: Bool)? {
        guard let input = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(input, kTISPropertyUnicodeKeyLayoutData)
        else { return nil }
        let layout = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        let wanted = String(character)
        return layout.withUnsafeBytes { raw -> (code: UInt16, shift: Bool)? in
            guard let base = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return nil }
            let plain = [(false, false), (false, true)], withCommand = [(true, false), (true, true)]
            for (cmd, shift) in command ? withCommand + plain : plain + withCommand {
                let held = (cmd ? UInt32(cmdKey >> 8) : 0) | (shift ? UInt32(shiftKey >> 8) : 0)
                // Keypad keys (65...92) give the same characters; the main ones come first.
                for code in UInt16(0)..<128 where !(65...92).contains(code) {
                    var dead: UInt32 = 0
                    var length = 0
                    var units = [UniChar](repeating: 0, count: 4)
                    let status = UCKeyTranslate(
                        base, code, UInt16(kUCKeyActionDown), held,
                        UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask),
                        &dead, units.count, &length, &units
                    )
                    if status == noErr, length > 0, String(utf16CodeUnits: units, count: length) == wanted {
                        return (code, shift)
                    }
                }
            }
            return nil
        }
    }
}
