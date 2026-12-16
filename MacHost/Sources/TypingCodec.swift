import CryptoKit
import Foundation

/// Whether the tablet may type on this Mac right now; the raw value is sent.
enum TypingStatus: UInt8 {
    case allowed = 0
    /// Plain Wi-Fi with an app that does not encrypt: typing would be readable.
    case needsPrivateLink = 1
    /// Touch input is switched off on the Mac.
    case inputOff = 2
    /// macOS has not granted Accessibility.
    case needsAccessibility = 3
    /// Over USB: prove first that you are paired. Comes with a challenge.
    case needsProof = 4
    /// The proof fits no tablet that is paired now.
    case notPaired = 5

    /// `openAdb`: a tablet is attached to adb over an unencrypted network, so
    /// what looks like USB may be plain Wi-Fi.
    static func of(
        link: ClientLink, encrypted: Bool = false, openAdb: Bool = false,
        inputEnabled: Bool, trusted: Bool, proven: Bool
    ) -> TypingStatus {
        guard link != .wifi || encrypted, !(link == .usb && openAdb) else { return .needsPrivateLink }
        guard inputEnabled else { return .inputOff }
        guard trusted else { return .needsAccessibility }
        return proven ? .allowed : .needsProof
    }
}

struct KeyModifiers: OptionSet, Hashable {
    let rawValue: UInt8
    static let shift = KeyModifiers(rawValue: 1)
    static let control = KeyModifiers(rawValue: 2)
    static let option = KeyModifiers(rawValue: 4)
    static let command = KeyModifiers(rawValue: 8)
    static let all: KeyModifiers = [.shift, .control, .option, .command]
}

enum KeyAction: UInt8 {
    case down = 0, up = 1, tap = 2
}

enum TypingInput: Equatable {
    case text(String)
    /// `key` is an ASCII character (for shortcuts) or a `SpecialKey`.
    case key(UInt8, KeyModifiers, KeyAction)
}

/// Keys that are not characters, numbered from 128 so they never collide with ASCII.
enum SpecialKey: UInt8, CaseIterable {
    case escape = 128, tab, enter, backspace, forwardDelete
    case left, right, up, down, home, end, pageUp, pageDown
    case f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11, f12
    case shift, control, option, command

    /// The macOS virtual key code (kVK_*); these do not depend on the layout.
    var keyCode: UInt16 {
        switch self {
        case .escape: return 53
        case .tab: return 48
        case .enter: return 36
        case .backspace: return 51
        case .forwardDelete: return 117
        case .left: return 123
        case .right: return 124
        case .up: return 126
        case .down: return 125
        case .home: return 115
        case .end: return 119
        case .pageUp: return 116
        case .pageDown: return 121
        case .f1: return 122
        case .f2: return 120
        case .f3: return 99
        case .f4: return 118
        case .f5: return 96
        case .f6: return 97
        case .f7: return 98
        case .f8: return 100
        case .f9: return 101
        case .f10: return 109
        case .f11: return 103
        case .f12: return 111
        case .shift: return 56
        case .control: return 59
        case .option: return 58
        case .command: return 55
        }
    }

    var modifier: KeyModifiers? {
        switch self {
        case .shift: return .shift
        case .control: return .control
        case .option: return .option
        case .command: return .command
        default: return nil
        }
    }
}

/// The typing messages after their type byte. Text and keys start with the
/// secret the Mac sent this connection once typing was allowed.
///
/// Any program on the Mac or the tablet can reach the USB port, and this app
/// may type where they may not. So over USB the secret has a price: an HMAC of
/// a random challenge with the key that pairing gave the tablet.
enum TypingCodec {
    static let secretLength = 8
    static let maxTextBytes = 4096
    static let proofLength = 32
    /// A tablet paired with several Macs cannot tell which one this is, and
    /// sends a proof for each.
    static let maxProofs = 8

    static func proof(token: Data, challenge: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(
            for: Data("typing-over-usb-1".utf8) + challenge, using: SymmetricKey(data: token)
        ))
    }

    /// `body`: [count][proof 32 × count]. Nil while incomplete, empty when it
    /// makes no sense.
    static func parseProofs(_ body: Data) -> [Data]? {
        guard let count = body.first.map(Int.init) else { return nil }
        guard (1...maxProofs).contains(count) else { return [] }
        guard body.count >= 1 + count * proofLength else { return nil }
        let bytes = Data(body.dropFirst())
        return (0..<count).map { Data(bytes.dropFirst($0 * proofLength).prefix(proofLength)) }
    }

    enum Parsed: Equatable {
        case incomplete
        /// Where the next message starts is unknown.
        case malformed
        /// `input` is nil when the secret is wrong or the content makes no sense.
        case message(length: Int, input: TypingInput?)
    }

    /// `body`: [secret 8][length, 2 bytes big-endian][UTF-8 text]
    static func parseText(_ body: Data, secret: Data) -> Parsed {
        let header = secretLength + 2
        guard body.count >= header else { return .incomplete }
        let bytes = [UInt8](body.prefix(header))
        let count = Int(bytes[secretLength]) << 8 | Int(bytes[secretLength + 1])
        guard (1...maxTextBytes).contains(count) else { return .malformed }
        guard body.count >= header + count else { return .incomplete }
        let text = String(data: Data(body.dropFirst(header).prefix(count)), encoding: .utf8)
        let known = Data(bytes.prefix(secretLength)) == secret
        return .message(length: header + count, input: known ? text.map(TypingInput.text) : nil)
    }

    /// `body`: [secret 8][key][modifiers][action]
    static func parseKey(_ body: Data, secret: Data) -> Parsed {
        let length = secretLength + 3
        guard body.count >= length else { return .incomplete }
        let bytes = [UInt8](body.prefix(length))
        let key = bytes[secretLength]
        let known = Data(bytes.prefix(secretLength)) == secret
        guard known, (32...126).contains(key) || SpecialKey(rawValue: key) != nil,
              let action = KeyAction(rawValue: bytes[secretLength + 2])
        else { return .message(length: length, input: nil) }
        let modifiers = KeyModifiers(rawValue: bytes[secretLength + 1]).intersection(.all)
        return .message(length: length, input: .key(key, modifiers, action))
    }
}
