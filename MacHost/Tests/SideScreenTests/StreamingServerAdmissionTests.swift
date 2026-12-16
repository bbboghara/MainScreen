import CryptoKit
import Foundation
import Network
import os
import XCTest
@testable import SideScreen

/// USB and Wi-Fi share one listener, and the stream only changes hands once
/// the newcomer has been let in (#69, #70).
final class StreamingServerAdmissionTests: XCTestCase {
    private let token = Data(repeating: 7, count: 32)

    /// A raw TCP client that collects everything the server sends.
    private final class Client {
        let conn: NWConnection
        private let lock = NSLock()
        private var bytes = Data()
        private var ended = false

        init(host: String, port: UInt16) {
            conn = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
            conn.start(queue: DispatchQueue(label: "StreamingServerAdmissionTests.client"))
            read()
        }

        private func read() {
            conn.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, isComplete, error in
                guard let self = self else { return }
                let done = isComplete || error != nil
                self.lock.withLock {
                    self.bytes.append(data ?? Data())
                    self.ended = self.ended || done
                }
                if !done { self.read() }
            }
        }

        func send(_ data: Data) { conn.send(content: data, completion: .contentProcessed { _ in }) }
        var received: Data { lock.withLock { bytes } }
        var isClosed: Bool { lock.withLock { ended } }
    }

    private func eventually(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<150 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("Timed out: \(what)")
    }

    private func settle() async throws { try await Task.sleep(nanoseconds: 400_000_000) }

    private func makeServer(wifi: Bool = true) async throws -> (StreamingServer, UInt16) {
        let server = StreamingServer(port: 0)
        server.expectedAuthToken = wifi ? token : nil
        try await server.start()
        return (server, try XCTUnwrap(server.boundPort))
    }

    private func lanHost() throws -> String {
        guard let host = LANAddressResolver.primaryIPv4() else { throw XCTSkip("no LAN address on this machine") }
        return host
    }

    private func wifiHello(_ token: Data) -> Data {
        Data(HandshakeCodec.requestMagic) + token + Data([3]) + Data("Tab".utf8)
    }

    func testUSBThenWiFiThenUSBOnOneServer() async throws {
        let host = try lanHost()
        let (server, port) = try await makeServer()
        defer { server.stop() }

        let usb = Client(host: "127.0.0.1", port: port)
        usb.send(Data([8]))
        try await eventually("USB streams") { usb.received.first == 1 }

        let wifi = Client(host: host, port: port)
        wifi.send(wifiHello(token))
        try await eventually("Wi-Fi streams") { wifi.received.count >= 5 + 13 }
        try await eventually("USB was replaced") { usb.isClosed }

        let usbAgain = Client(host: "127.0.0.1", port: port)
        usbAgain.send(Data([8]))
        try await eventually("USB streams again") { usbAgain.received.first == 1 }
        try await eventually("Wi-Fi was replaced") { wifi.isClosed }
    }

    func testTypingOverUSBNeedsThePairingKey() async throws {
        let (server, port) = try await makeServer(wifi: false)
        defer { server.stop() }
        server.accessibilityGranted = { true }
        server.pairingToken = { [token] in token }

        /// The last typing status the client got: [29][status][8 bytes].
        func status(_ client: Client, _ wanted: TypingStatus) async throws -> Data {
            let mark = Data([29, wanted.rawValue])
            try await eventually("status \(wanted)") {
                client.received.range(of: mark).map { client.received.endIndex - $0.upperBound >= 8 } ?? false
            }
            let bytes = client.received
            return Data(bytes[try XCTUnwrap(bytes.range(of: mark)).upperBound...].prefix(8))
        }

        let stranger = Client(host: "127.0.0.1", port: port)
        stranger.send(Data([8, 28]))
        let first = try await status(stranger, .needsProof)
        stranger.send(Data([27, 1]) + TypingCodec.proof(token: Data(repeating: 9, count: 32), challenge: first))
        let refused = try await status(stranger, .notPaired)
        XCTAssertEqual(refused, Data(count: 8))
        // One paired with many Macs tries its other keys, each time with a new challenge.
        stranger.send(Data([28]))
        let asked = Data([29, TypingStatus.needsProof.rawValue])
        var next = first
        try await eventually("another challenge") {
            guard let range = stranger.received.range(of: asked, options: .backwards),
                  stranger.received.endIndex - range.upperBound >= 8 else { return false }
            next = Data(stranger.received[range.upperBound...].prefix(8))
            return next != first
        }
        stranger.send(Data([27, 1]) + TypingCodec.proof(token: token, challenge: next))
        _ = try await status(stranger, .allowed)

        let tablet = Client(host: "127.0.0.1", port: port)
        tablet.send(Data([8, 28]))
        let challenge = try await status(tablet, .needsProof)
        XCTAssertNotEqual(challenge, first)
        tablet.send(Data([27, 2]) + Data(count: 32) + TypingCodec.proof(token: token, challenge: challenge))
        let secret = try await status(tablet, .allowed)
        XCTAssertNotEqual(secret, challenge)
    }

    func testMouseMessagesArriveOnceTheTabletHasAsked() async throws {
        let (server, port) = try await makeServer()
        defer { server.stop() }
        let arrived = expectation(description: "the mouse message")
        server.onMouse = { message in
            XCTAssertEqual(message, MouseMessage(x: 0.5, y: 0.25, buttons: 2, wheelX: -1, wheelY: 2))
            arrived.fulfill()
        }
        let tablet = Client(host: "127.0.0.1", port: port)
        tablet.send(Data([8, 25]))
        try await eventually("the Mac says it takes them") { tablet.received.last == 25 }
        tablet.send(Data([26, 2, 0, 0, 0, 63, 0, 0, 128]))
        tablet.send(Data([62, 0, 0, 128, 191, 0, 0, 0, 64]))
        await fulfillment(of: [arrived], timeout: 5)
    }

    func testAWebPageOnTheMacGetsNowhere() async throws {
        let (server, port) = try await makeServer()
        defer { server.stop() }
        let admitted = OSAllocatedUnfairLock(initialState: 0)
        server.onClientConnected = { _ in admitted.withLock { $0 += 1 } }
        server.onMouse = { _ in XCTFail("the page moved the mouse") }
        server.onTouchEvent = { _, _, _, _, _, _ in XCTFail("the page touched the screen") }
        let tablet = Client(host: "127.0.0.1", port: port)
        tablet.send(Data([8]))
        try await eventually("tablet admitted") { admitted.withLock { $0 } == 1 }

        let page = Client(host: "127.0.0.1", port: port)
        page.send(Data("POST / HTTP/1.1\r\n\r\n".utf8) + Data([26, 1]) + Data(count: 16) + Data([2, 1]) + Data(count: 12))
        try await eventually("page turned away") { page.isClosed }
        try await settle()
        XCTAssertFalse(tablet.isClosed)
        XCTAssertEqual(admitted.withLock { $0 }, 1)
    }

    func testTheLinkIsMeasuredOnlyWithATabletThatAnswers() async throws {
        let (server, port) = try await makeServer()
        defer { server.stop() }
        let old = Client(host: "127.0.0.1", port: port)
        old.send(Data([8]))
        try await eventually("display config") { !old.received.isEmpty }
        try await settle()
        let sizeBefore = old.received.count
        try await settle()
        XCTAssertEqual(old.received.count, sizeBefore, "an older tablet would not know the message")
        XCTAssertNil(server.linkMeter.sample(at: StreamingServer.clock()))

        let tablet = Client(host: "127.0.0.1", port: port)
        tablet.send(Data([8, 32]))
        let mark = Data([33, 0, 0, 0, 0, 0, 0])
        try await eventually("a probe") {
            tablet.received.range(of: mark).map { tablet.received.endIndex - $0.upperBound >= 2 } ?? false
        }
        let start = try XCTUnwrap(tablet.received.range(of: mark)).lowerBound
        tablet.send(Data(tablet.received[start...].prefix(9)))
        try await eventually("its delay") { server.linkMeter.sample(at: StreamingServer.clock()) != nil }
    }

    func testSoundGoesOnlyToATabletThatPlaysIt() async throws {
        let (server, port) = try await makeServer()
        defer { server.stop() }
        let offered = Flag(), chosen = Flag()
        server.onSoundSupported = { offered.set() }
        server.onSoundOutputChosen = { if $0 { chosen.set() } }
        let packet = Data("a packet of sound".utf8)

        let old = Client(host: "127.0.0.1", port: port)
        old.send(Data([8]))
        try await eventually("display config") { !old.received.isEmpty }
        server.sendSound(packet)
        server.sendSoundOutput(onTablet: true)
        try await settle()
        XCTAssertNil(old.received.range(of: packet), "an older tablet would not know the message")
        XCTAssertFalse(offered.isSet)

        let tablet = Client(host: "127.0.0.1", port: port)
        tablet.send(Data([8, 34, 36, 1]))
        try await eventually("the offer") { offered.isSet && chosen.isSet }
        server.sendSoundOutput(onTablet: true)
        server.sendSound(packet)
        try await eventually("the sound") { tablet.received.range(of: Data([35, 0, 17]) + packet) != nil }
        XCTAssertNotNil(tablet.received.range(of: Data([36, 1])))
        XCTAssertNil(old.received.range(of: packet))
    }

    private final class Flag {
        private let lock = NSLock()
        private var value = false
        func set() { lock.withLock { value = true } }
        var isSet: Bool { lock.withLock { value } }
    }

    func testATouchFarOffTheScreenIsBroughtBack() async throws {
        let (server, port) = try await makeServer()
        defer { server.stop() }
        let arrived = expectation(description: "the touch")
        server.onTouchEvent = { x, y, _, _, _, _ in
            XCTAssertEqual(x, 2)
            XCTAssertEqual(y, 0)
            arrived.fulfill()
        }
        let tablet = Client(host: "127.0.0.1", port: port)
        // The largest float, something that is no number, finger moved.
        tablet.send(Data([8, 2, 1, 255, 255, 127, 127, 0, 0, 192, 127, 1, 0, 0, 0]))
        await fulfillment(of: [arrived], timeout: 5)
    }

    /// Greets the server the encrypted way and waits for its answer.
    private func greet(_ client: Client, _ magic: [UInt8], token: Data) async throws -> SecureChannel {
        let key = P256.KeyAgreement.PrivateKey()
        let hello = Data(magic) + key.publicKey.compressedRepresentation
        client.send(hello)
        try await eventually("the Mac's answer") { client.received.count >= 102 }
        let answer = Data(client.received.prefix(102))
        let point = Data(answer[5..<70])
        let keys = try SecureHandshake.deriveKeys(
            own: key, peer: .init(x963Representation: point), token: token, transcript: hello + point)
        XCTAssertEqual(answer.prefix(5), Data(SecureHandshake.replyMagic) + [0])
        XCTAssertEqual(keys.confirmation == answer.suffix(32), token == self.token || token == SecureHandshake.noToken)
        return SecureChannel(sendKey: keys.fromTablet, receiveKey: keys.fromMac)
    }

    func testAnEncryptedTabletStreamsAndMayType() async throws {
        let (server, port) = try await makeServer()
        defer { server.stop() }
        server.accessibilityGranted = { true }
        let tablet = Client(host: try lanHost(), port: port)
        let channel = try await greet(tablet, SecureHandshake.connectMagic, token: token)
        tablet.send(try channel.seal(Data([3]) + Data("Tab".utf8) + Data([8, 28])))
        // Display config 13, typing status 10, each in a record of its own.
        try await eventually("config and status") { tablet.received.count >= 102 + 33 + 30 }
        let opened = try channel.open(Data(tablet.received.dropFirst(102)))
        XCTAssertEqual(opened.first, 1)
        XCTAssertNotNil(opened.range(of: Data([29, TypingStatus.allowed.rawValue])))
    }

    func testWithoutThePairingKeyNothingGetsThrough() async throws {
        let (server, port) = try await makeServer()
        defer { server.stop() }
        let stranger = Client(host: try lanHost(), port: port)
        let channel = try await greet(stranger, SecureHandshake.connectMagic, token: Data(repeating: 9, count: 32))
        stranger.send(try channel.seal(Data([3]) + Data("Tab".utf8) + Data([8])))
        try await eventually("thrown out") { stranger.isClosed }
        XCTAssertEqual(stranger.received.count, 102)
    }

    func testTheCodeAndTheKeyItBuysAreEncrypted() async throws {
        let (server, port) = try await makeServer()
        defer { server.stop() }
        server.expectedPairingCode = "12345678"
        let tablet = Client(host: try lanHost(), port: port)
        let channel = try await greet(tablet, SecureHandshake.pairMagic, token: SecureHandshake.noToken)
        tablet.send(try channel.seal(Data("12345678".utf8) + Data([3]) + Data("Tab".utf8)))
        try await eventually("closed") { tablet.isClosed }
        XCTAssertNil(tablet.received.range(of: token))
        let opened = try channel.open(Data(tablet.received.dropFirst(102)))
        XCTAssertEqual(opened.prefix(37), Data(HandshakeCodec.pairingResponseMagic) + [0] + token)
    }

    func testReportsHowTheTabletIsConnected() async throws {
        let host = try lanHost()
        let (server, port) = try await makeServer()
        defer { server.stop() }
        let links = OSAllocatedUnfairLock<[ClientLink]>(initialState: [])
        server.onClientConnected = { link in links.withLock { $0.append(link) } }

        let usb = Client(host: "127.0.0.1", port: port)
        usb.send(Data([8]))
        try await eventually("USB is reported") { links.withLock { $0 } == [.usb] }
        let wifi = Client(host: host, port: port)
        wifi.send(wifiHello(token))
        try await eventually("Wi-Fi is reported") { links.withLock { $0 } == [.usb, .wifi] }
    }

    func testRejectedAndSilentPeersLeaveTheStreamAlone() async throws {
        let host = try lanHost()
        let (server, port) = try await makeServer()
        defer { server.stop() }
        var disconnects = 0
        server.onClientDisconnected = { disconnects += 1 }

        let usb = Client(host: "127.0.0.1", port: port)
        usb.send(Data([8]))
        try await eventually("USB streams") { usb.received.first == 1 }

        let scan = Client(host: host, port: port)
        let stranger = Client(host: host, port: port)
        stranger.send(wifiHello(Data(repeating: 9, count: 32)))
        try await eventually("wrong token is closed") { stranger.isClosed }

        // The tablet's checklist: wait for one byte, then hang up.
        let probe = Client(host: "127.0.0.1", port: port)
        try await eventually("probe is answered") { probe.received.first == 1 }
        probe.conn.cancel()
        scan.conn.cancel()
        try await Task.sleep(nanoseconds: 1_300_000_000)

        XCTAssertFalse(usb.isClosed)
        XCTAssertEqual(disconnects, 0)
        let before = usb.received.count
        usb.send(Data([4]) + Data(repeating: 0, count: 8))
        try await eventually("stream still answers pings") { usb.received.count == before + 9 }
    }

    func testWiFiIsRefusedWhenSwitchedOff() async throws {
        let host = try lanHost()
        let (server, port) = try await makeServer(wifi: false)
        defer { server.stop() }

        let wifi = Client(host: host, port: port)
        wifi.send(wifiHello(token))
        try await eventually("Wi-Fi refused") { wifi.isClosed }
        XCTAssertTrue(wifi.received.isEmpty)
    }

    func testSilentLegacyUSBClientIsAdmittedAfterGrace() async throws {
        let (server, port) = try await makeServer()
        defer { server.stop() }
        var connects = 0
        server.onClientConnected = { _ in connects += 1 }

        let legacy = Client(host: "127.0.0.1", port: port)
        try await settle()
        XCTAssertEqual(connects, 0)
        try await eventually("legacy app admitted") { connects == 1 }
        XCTAssertFalse(legacy.isClosed)
    }

    /// The no-monitor fallback: Wi-Fi opens and closes on a running server.
    func testWiFiOpensAndClosesWithoutARestart() async throws {
        let host = try lanHost()
        let (server, port) = try await makeServer(wifi: false)
        defer { server.stop() }

        server.expectedAuthToken = token
        let first = Client(host: host, port: port)
        first.send(wifiHello(token))
        try await eventually("Wi-Fi streams once opened") { first.received.count >= 5 + 13 }

        // Fallback never installs a code, so pairing must fail.
        let pairing = Client(host: host, port: port)
        pairing.send(Data(HandshakeCodec.pairingRequestMagic) + Data("12345678".utf8)
            + Data(repeating: 0, count: 24) + Data([3]) + Data("New".utf8))
        try await eventually("pairing refused") { pairing.isClosed }
        XCTAssertEqual(Array(pairing.received), HandshakeCodec.pairingResponseMagic + [PairingStatus.invalidCode.rawValue])

        server.expectedAuthToken = nil
        let second = Client(host: host, port: port)
        second.send(wifiHello(token))
        try await eventually("new Wi-Fi client refused once closed") { second.isClosed }
        XCTAssertTrue(second.received.isEmpty)
        XCTAssertFalse(first.isClosed, "the running stream stays")
    }

    func testTokenResetDropsWiFiAndRefusesTheOldToken() async throws {
        let host = try lanHost()
        let (server, port) = try await makeServer()
        defer { server.stop() }
        let fresh = Data(repeating: 8, count: 32)

        let wifi = Client(host: host, port: port)
        wifi.send(wifiHello(token))
        try await eventually("Wi-Fi streams") { wifi.received.count >= 5 + 13 }
        server.revokeAuthToken(replacement: fresh)
        try await eventually("Wi-Fi dropped") { wifi.isClosed }

        let old = Client(host: host, port: port)
        old.send(wifiHello(token))
        try await eventually("old token refused") { old.isClosed }
        XCTAssertEqual(old.received.last, HandshakeStatus.invalidToken.rawValue)

        let usb = Client(host: "127.0.0.1", port: port)
        usb.send(Data([8]))
        try await eventually("USB streams") { usb.received.first == 1 }
        server.revokeAuthToken(replacement: token)
        try await settle()
        XCTAssertFalse(usb.isClosed, "a reset leaves USB alone")
    }

    /// A probe whose app was frozen half way looks like a silent old client.
    /// The code was on screen before the reset, so whoever is being locked
    /// out may have read it: it must not hand out the new token.
    func testTokenResetAlsoVoidsThePairingCode() async throws {
        let host = try lanHost()
        let (server, port) = try await makeServer()
        defer { server.stop() }
        let fresh = Data(repeating: 8, count: 32)
        let hello = { (code: String) in
            Data(HandshakeCodec.pairingRequestMagic) + Data(code.utf8) + Data(count: 32 - code.utf8.count)
                + Data([3]) + Data("Tab".utf8)
        }

        server.expectedPairingCode = "12345678"
        server.revokeAuthToken(replacement: fresh)
        let stale = Client(host: host, port: port)
        stale.send(hello("12345678"))
        try await eventually("stale code answered") { stale.isClosed }
        XCTAssertNil(stale.received.range(of: fresh))

        // The same request with a code issued after the reset does work.
        server.expectedPairingCode = "87654321"
        let paired = Client(host: host, port: port)
        paired.send(hello("87654321"))
        try await eventually("new code answered") { paired.isClosed }
        XCTAssertNotNil(paired.received.range(of: fresh))
    }

    func testAReplacedTabletIsToldSo() async throws {
        let (server, port) = try await makeServer()
        defer { server.stop() }
        let first = Client(host: "127.0.0.1", port: port)
        first.send(Data([8]))
        try await eventually("first streams") { first.received.count >= 13 }
        let second = Client(host: "127.0.0.1", port: port)
        second.send(Data([8]))
        try await eventually("first replaced") { first.isClosed }
        XCTAssertEqual(first.received.last, 19)
        XCTAssertFalse(second.isClosed)

        // A server that merely stops must not say so: the tablet should come back.
        try await eventually("second streams") { second.received.count >= 13 }
        server.stop()
        try await eventually("second closed") { second.isClosed }
        XCTAssertNotEqual(second.received.last, 19)
    }

    func testSilentUSBPeerDoesNotReplaceAStream() async throws {
        let (server, port) = try await makeServer()
        defer { server.stop() }
        let usb = Client(host: "127.0.0.1", port: port)
        usb.send(Data([8]))
        try await eventually("USB streams") { usb.received.first == 1 }

        let silent = Client(host: "127.0.0.1", port: port)
        try await Task.sleep(nanoseconds: 1_500_000_000)
        XCTAssertFalse(usb.isClosed)
        silent.conn.cancel()
    }

    func testIdleNetworkConnectionsAreCappedAndDoNotShutATabletOut() async throws {
        let host = try lanHost()
        let (server, port) = try await makeServer()
        defer { server.stop() }
        let cap = StreamingServer.maxPendingNetworkConnections

        var idle: [Client] = []
        for _ in 0..<(cap + 4) { idle.append(Client(host: host, port: port)) }
        try await eventually("idle ones past the cap are closed") { idle.filter(\.isClosed).count == 4 }

        let wifi = Client(host: host, port: port)
        wifi.send(wifiHello(token))
        try await eventually("a paired tablet still gets in") { wifi.received.count >= 5 + 13 }
    }

    /// No frame is sent here, so only the hang-up itself can end the session.
    func testHangUpIsReportedWithoutAFrameBeingSent() async throws {
        let (server, port) = try await makeServer()
        defer { server.stop() }
        var disconnects = 0
        server.onClientDisconnected = { disconnects += 1 }
        let usb = Client(host: "127.0.0.1", port: port)
        usb.send(Data([8]))
        try await eventually("USB streams") { usb.received.first == 1 }
        usb.conn.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in })
        try await eventually("disconnect reported") { disconnects == 1 }
        try await settle()
        XCTAssertEqual(disconnects, 1)
    }
}
