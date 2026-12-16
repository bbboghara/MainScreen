import CryptoKit
import Foundation

enum SecureChannelError: Error {
    case badKey
    case badRecord
}

/// The encrypted form of the network handshake. USB does not use it.
///
/// Tablet: [magic 4][its one-time P-256 key, compressed, 33]
/// Mac:    [SSWF 4][status 1 = 0][its one-time key, uncompressed, 65][confirmation 32]
/// Then records in both directions, see SecureChannel.
///
/// The keys come from both one-time keys and the pairing key, which is never
/// sent: without it nobody can pose as either side, and learning it later does
/// not open what was recorded. The greeting has the 37 bytes a Mac that
/// predates it reads before answering that it does not know the magic.
enum SecureHandshake {
    /// Connect; the first record is [name_len 1][name N].
    static let connectMagic: [UInt8] = [0x53, 0x53, 0x57, 0x45]  // "SSWE"
    /// Code pairing; the first record is [code 8][name_len 1][name N]. There is
    /// no pairing key yet, so this keeps out listeners but not an impostor.
    static let pairMagic: [UInt8] = [0x53, 0x53, 0x50, 0x45]  // "SSPE"
    static let replyMagic: [UInt8] = [0x53, 0x53, 0x57, 0x46]  // "SSWF"
    static let helloLength = 37
    static let noToken = Data(count: 32)

    /// The Mac's part.
    static func answer(
        hello: Data, token: Data, key: P256.KeyAgreement.PrivateKey = .init()
    ) throws -> (reply: Data, channel: SecureChannel) {
        guard hello.count == helloLength,
              let peer = try? P256.KeyAgreement.PublicKey(compressedRepresentation: Data(hello.dropFirst(4))) else {
            throw SecureChannelError.badKey
        }
        let own = key.publicKey.x963Representation
        let keys = try deriveKeys(own: key, peer: peer, token: token, transcript: hello + own)
        return (
            Data(replyMagic) + [0] + own + keys.confirmation,
            SecureChannel(sendKey: keys.fromMac, receiveKey: keys.fromTablet)
        )
    }

    static func deriveKeys(
        own: P256.KeyAgreement.PrivateKey, peer: P256.KeyAgreement.PublicKey, token: Data, transcript: Data
    ) throws -> (fromTablet: SymmetricKey, fromMac: SymmetricKey, confirmation: Data) {
        let okm = try own.sharedSecretFromKeyAgreement(with: peer).hkdfDerivedSymmetricKey(
            using: SHA256.self, salt: token,
            sharedInfo: Data("sidescreen-secure-1".utf8) + Data(SHA256.hash(data: transcript)),
            outputByteCount: 96
        ).withUnsafeBytes { Data($0) }
        return (SymmetricKey(data: okm[0..<32]), SymmetricKey(data: okm[32..<64]), Data(okm[64..<96]))
    }
}

/// Both directions of one encrypted connection, as records of
/// [length 4][AES-256-GCM ciphertext and its 16-byte tag].
///
/// The nonce is a counter that is not sent, so a record that is changed,
/// repeated, dropped or out of order fails to open. Sending and receiving may
/// happen on different threads, but each must be in order.
final class SecureChannel {
    static let maxPlaintext = 65_536
    private static let tagLength = 16

    private let sendKey: SymmetricKey
    private let receiveKey: SymmetricKey
    private var sent: UInt64 = 0
    private var received: UInt64 = 0
    private var pending = Data()

    init(sendKey: SymmetricKey, receiveKey: SymmetricKey) {
        self.sendKey = sendKey
        self.receiveKey = receiveKey
    }

    private static func nonce(_ counter: UInt64) throws -> AES.GCM.Nonce {
        try AES.GCM.Nonce(data: Data(count: 4) + withUnsafeBytes(of: counter.bigEndian) { Data($0) })
    }

    func seal(_ plaintext: Data) throws -> Data {
        let records = plaintext.count / Self.maxPlaintext + 1
        var out = Data(capacity: plaintext.count + records * (4 + Self.tagLength))
        var rest = plaintext[...]
        while !rest.isEmpty {
            let piece = rest.prefix(Self.maxPlaintext)
            rest = rest.dropFirst(piece.count)
            let header = withUnsafeBytes(of: UInt32(piece.count + Self.tagLength).bigEndian) { Data($0) }
            let box = try AES.GCM.seal(piece, using: sendKey, nonce: Self.nonce(sent), authenticating: header)
            sent += 1
            out.append(header)
            out.append(box.ciphertext)
            out.append(box.tag)
        }
        return out
    }

    /// What the records completed by `bytes` say; empty while one is incomplete.
    func open(_ bytes: Data) throws -> Data {
        pending.append(bytes)
        var out = Data()
        while pending.count >= 4 {
            let header = Data(pending.prefix(4))
            let length = header.reduce(0) { $0 << 8 | Int($1) }
            guard length > Self.tagLength, length <= Self.maxPlaintext + Self.tagLength else {
                throw SecureChannelError.badRecord
            }
            guard pending.count >= 4 + length else { break }
            let body = pending.dropFirst(4).prefix(length)
            let box = try AES.GCM.SealedBox(
                nonce: Self.nonce(received), ciphertext: body.dropLast(Self.tagLength), tag: body.suffix(Self.tagLength))
            out.append(try AES.GCM.open(box, using: receiveKey, authenticating: header))
            received += 1
            pending = Data(pending.dropFirst(4 + length))
        }
        return out
    }
}
