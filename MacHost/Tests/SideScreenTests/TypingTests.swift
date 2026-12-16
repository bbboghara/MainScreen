import Carbon.HIToolbox
import CoreGraphics
import XCTest
@testable import SideScreen

final class TypingTests: XCTestCase {
    private let secret = Data(1...8)

    private func text(_ string: String, secret: Data? = nil) -> Data {
        let utf8 = Data(string.utf8)
        return (secret ?? self.secret) + Data([UInt8(utf8.count >> 8), UInt8(utf8.count & 0xFF)]) + utf8
    }

    private func recorder() -> (KeyboardInjector, () -> [CGEvent]) {
        final class Box { var events: [CGEvent] = [] }
        let box = Box()
        return (KeyboardInjector(source: nil) { box.events.append($0) }, { box.events })
    }

    private func codes(_ events: [CGEvent]) -> [Int64] {
        events.map { $0.getIntegerValueField(.keyboardEventKeycode) }
    }

    func testTextRoundTrip() {
        let body = text("नमस्ते 🙂")
        XCTAssertEqual(TypingCodec.parseText(body + Data([4]), secret: secret),
                       .message(length: body.count, input: .text("नमस्ते 🙂")))
        XCTAssertEqual(TypingCodec.parseText(body.dropLast(), secret: secret), .incomplete)
    }

    func testWrongSecretIsSkippedWhole() {
        let body = text("rm", secret: Data(repeating: 0, count: 8))
        XCTAssertEqual(TypingCodec.parseText(body, secret: secret), .message(length: body.count, input: nil))
        XCTAssertEqual(TypingCodec.parseKey(Data(repeating: 0, count: 8) + Data([99, 8, 2]), secret: secret),
                       .message(length: 11, input: nil))
    }

    func testLengthIsBounded() {
        XCTAssertEqual(TypingCodec.parseText(secret + Data([0, 0]), secret: secret), .malformed)
        XCTAssertEqual(TypingCodec.parseText(secret + Data([0xFF, 0xFF]), secret: secret), .malformed)
    }

    func testKey() {
        XCTAssertEqual(TypingCodec.parseKey(secret + Data([99, 8, 2]), secret: secret),
                       .message(length: 11, input: .key(99, .command, .tap)))
        XCTAssertEqual(TypingCodec.parseKey(secret + Data([7, 0, 2]), secret: secret), .message(length: 11, input: nil))
    }

    func testStatus() {
        XCTAssertEqual(TypingStatus.of(link: .wifi, inputEnabled: true, trusted: true, proven: true), .needsPrivateLink)
        XCTAssertEqual(TypingStatus.of(link: .usb, inputEnabled: true, trusted: true, proven: true), .allowed)
        XCTAssertEqual(TypingStatus.of(link: .vpn, inputEnabled: true, trusted: true, proven: true), .allowed)
        XCTAssertEqual(TypingStatus.of(link: .vpn, inputEnabled: false, trusted: true, proven: true), .inputOff)
        XCTAssertEqual(TypingStatus.of(link: .usb, inputEnabled: true, trusted: false, proven: true), .needsAccessibility)
    }

    func testWiFiIsFineOnceEncrypted() {
        func status(_ link: ClientLink, encrypted: Bool, openAdb: Bool = false) -> TypingStatus {
            .of(link: link, encrypted: encrypted, openAdb: openAdb, inputEnabled: true, trusted: true, proven: true)
        }
        XCTAssertEqual(status(.wifi, encrypted: true), .allowed)
        XCTAssertEqual(status(.wifi, encrypted: true, openAdb: true), .allowed)
        XCTAssertEqual(status(.wifi, encrypted: false), .needsPrivateLink)
        XCTAssertEqual(status(.usb, encrypted: false, openAdb: true), .needsPrivateLink)
    }

    func testUSBHasToProvePairing() {
        XCTAssertEqual(TypingStatus.of(link: .usb, inputEnabled: true, trusted: true, proven: false), .needsProof)
        // The same value is in the tablet app's tests.
        let proof = TypingCodec.proof(token: Data(repeating: 7, count: 32), challenge: Data(1...8))
        XCTAssertEqual(proof.map { String(format: "%02x", $0) }.joined(),
                       "adbf4765a62c4b2c54134dc3613f74954fa30783ffb4025b0bdaaab7acedd635")
        XCTAssertNil(TypingCodec.parseProofs(Data([1]) + proof.dropLast()))
        XCTAssertEqual(TypingCodec.parseProofs(Data([2]) + secret + Data(count: 24) + proof + Data([4])),
                       [secret + Data(count: 24), proof])
        XCTAssertEqual(TypingCodec.parseProofs(Data([0])), [])
        XCTAssertEqual(TypingCodec.parseProofs(Data([200])), [])
    }

    func testAdbOverPlainWiFiIsNotUSB() {
        XCTAssertEqual(TypingStatus.of(link: .usb, openAdb: true, inputEnabled: true, trusted: true, proven: true), .needsPrivateLink)
        XCTAssertEqual(TypingStatus.of(link: .vpn, openAdb: true, inputEnabled: true, trusted: true, proven: true), .allowed)
        for serial in ["10.0.0.5:5555", "tablet.local:5555", "adb-AAA._adb._tcp"] {
            XCTAssertTrue(StatusDetector.isOpenNetwork(serial), serial)
        }
        for serial in ["HA1ABCDE", "100.100.1.2:41000", "adb-AAA-x._adb-tls-connect._tcp", "emulator-5554", "localhost:5555"] {
            XCTAssertFalse(StatusDetector.isOpenNetwork(serial), serial)
        }
    }

    func testEveryCharacterHasAKeyWithCommand() {
        for code in UInt8(32)...126 {
            XCTAssertNotNil(KeyboardInjector.keyCode(for: Character(UnicodeScalar(code)), command: true), "\(code)")
        }
    }

    func testPiecesKeepCharactersWhole() {
        let family = "👨‍👩‍👧‍👦"
        let pieces = KeyboardInjector.pieces(of: "a\tb\n" + String(repeating: family, count: 5))
        XCTAssertEqual(Array(pieces.prefix(4)), ["a", "\t", "b", "\n"])
        XCTAssertEqual(pieces.dropFirst(4).joined(), String(repeating: family, count: 5))
        XCTAssertTrue(pieces.allSatisfy { $0.utf16.count <= KeyboardInjector.maxUnitsPerEvent })
    }

    func testShortcutPressesTheModifierAroundTheKey() {
        let (keyboard, events) = recorder()
        keyboard.handle(.key(SpecialKey.tab.rawValue, .command, .tap))
        XCTAssertEqual(codes(events()), [55, 48, 48, 55])
        XCTAssertTrue(events()[1].flags.contains(.maskCommand))
        XCTAssertFalse(events()[3].flags.contains(.maskCommand))
    }

    func testNothingStaysPressed() {
        let (keyboard, events) = recorder()
        keyboard.handle(.key(SpecialKey.command.rawValue, [], .down))
        keyboard.handle(.key(SpecialKey.left.rawValue, [], .down))
        keyboard.releaseAll()
        XCTAssertEqual(codes(events()), [55, 123, 123, 55])
        XCTAssertFalse(events()[3].flags.contains(.maskCommand))
        keyboard.releaseAll()
        XCTAssertEqual(events().count, 4)
    }

    func testFnStaysWithTheKeysThatHaveIt() {
        XCTAssertEqual(KeyboardInjector.ownFlags(UInt16(kVK_LeftArrow)), [.maskSecondaryFn, .maskNumericPad])
        XCTAssertEqual(KeyboardInjector.ownFlags(UInt16(kVK_ANSI_V)), [])
        let (keyboard, events) = recorder()
        keyboard.handle(.key(SpecialKey.left.rawValue, [], .tap))
        keyboard.handle(.key(UInt8(ascii: "v"), .command, .tap))
        XCTAssertTrue(events()[0].flags.contains(.maskSecondaryFn))
        // Nothing else either: any flag macOS put there makes it add the old ones.
        XCTAssertEqual(events()[3].flags, .maskCommand)
    }

    func testTypedTextCarriesNoModifiers() {
        let (keyboard, events) = recorder()
        keyboard.handle(.text("Hi"))
        XCTAssertEqual(events().count, 2)
        XCTAssertFalse(events()[0].flags.contains(.maskCommand))
    }
}
