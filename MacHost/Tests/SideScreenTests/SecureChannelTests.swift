import CryptoKit
import XCTest
@testable import SideScreen

final class SecureChannelTests: XCTestCase {
    private let token = Data(repeating: 7, count: 32)

    // Made with a third implementation; the tablet app's tests use the same.
    private let hello = "53535745020217e617f0b6443928278f96999e69a23a4f2c152bdf6d6cdf66e5b80282d4ed"
    private let reply =
        "535357460004d65a93977caa3d1b081852ff57a79e465f1660577304baead505dd3a48589cf35018" +
        "5e895372df6221ea3a137557e473fddb6755f05bd507c3c533fce9c91285ab4fe20dc9ae78f875ab" +
        "52cb20aca884abcbd3623f991017f64e972f8f841db4"
    private let fromTablet = "00000019cee60af4d73b758ed442416abda10127226032a9b06328a6fe"
    private let fromMac = "0000001cb75d9415091ea98bc658706e03d131d33e267e6eb5b16e088ae7fa37"

    private func hex(_ text: String) -> Data {
        let digits = Array(text)
        return Data(stride(from: 0, to: digits.count, by: 2).map { UInt8(String(digits[$0...$0 + 1]), radix: 16)! })
    }

    private func channels() -> (SecureChannel, SecureChannel) {
        let a = SymmetricKey(size: .bits256), b = SymmetricKey(size: .bits256)
        return (SecureChannel(sendKey: a, receiveKey: b), SecureChannel(sendKey: b, receiveKey: a))
    }

    func testBothAppsAgreeOnTheHandshake() throws {
        let key = try P256.KeyAgreement.PrivateKey(rawRepresentation: Data(repeating: 0x22, count: 32))
        let (answer, channel) = try SecureHandshake.answer(hello: hex(hello), token: token, key: key)
        XCTAssertEqual(answer, hex(reply))
        XCTAssertEqual(try channel.open(hex(fromTablet)), Data("hello Mac".utf8))
        XCTAssertEqual(try channel.seal(Data("hello tablet".utf8)), hex(fromMac))
    }

    func testAnotherPairingKeyDoesNotOpenAnything() throws {
        let key = try P256.KeyAgreement.PrivateKey(rawRepresentation: Data(repeating: 0x22, count: 32))
        let (answer, channel) = try SecureHandshake.answer(
            hello: hex(hello), token: Data(repeating: 9, count: 32), key: key)
        XCTAssertNotEqual(answer.suffix(32), hex(reply).suffix(32))
        XCTAssertThrowsError(try channel.open(hex(fromTablet)))
    }

    func testABadKeyIsRefused() {
        XCTAssertThrowsError(try SecureHandshake.answer(
            hello: Data(SecureHandshake.connectMagic) + Data(repeating: 0xFF, count: 33), token: token))
    }

    func testAnySizeArrivesWholeHoweverItIsCut() throws {
        let (mac, tablet) = channels()
        let large = Data((0..<200_001).map { UInt8(truncatingIfNeeded: $0) })
        let sealed = try mac.seal(Data([1])) + mac.seal(large) + mac.seal(Data()) + mac.seal(Data([2, 3]))
        var opened = Data()
        var rest = sealed[...]
        while !rest.isEmpty {
            opened += try tablet.open(Data(rest.prefix(7_777)))
            rest = rest.dropFirst(7_777)
        }
        XCTAssertEqual(opened, Data([1]) + large + Data([2, 3]))
    }

    func testDamagedAndRepeatedRecordsAreRefused() throws {
        let key = SymmetricKey(size: .bits256), other = SymmetricKey(size: .bits256)
        let sealed = try SecureChannel(sendKey: key, receiveKey: other).seal(Data("one".utf8))
        func receiver() -> SecureChannel { SecureChannel(sendKey: other, receiveKey: key) }
        for i in sealed.indices {
            var damaged = sealed
            damaged[i] ^= 1
            // A length that is now too large only waits for more.
            XCTAssertNotEqual(try? receiver().open(damaged), Data("one".utf8), "byte \(i)")
        }
        XCTAssertEqual(try receiver().open(sealed), Data("one".utf8))
        XCTAssertThrowsError(try receiver().open(sealed + sealed))
    }
}
