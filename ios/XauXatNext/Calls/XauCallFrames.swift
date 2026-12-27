import CryptoKit
import Foundation
@preconcurrency import WebRTC

/// One ephemeral key pair per call. Only public SPKI travels in the
/// authenticated contact channel. Never persist the private part in Rust.
struct XauCallKey {
    private static let prefix = Data([48, 42, 48, 5, 6, 3, 43, 101, 110, 3, 33, 0])
    private let secret = Curve25519.KeyAgreement.PrivateKey()

    var advertised: String {
        (Self.prefix + secret.publicKey.rawRepresentation).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
    }

    func agree(_ encoded: String) throws -> SymmetricKey {
        guard encoded.utf8.count == 60, !encoded.contains("+"), !encoded.contains("/"),
              let der = Data(base64Encoded: encoded.replacingOccurrences(of: "-", with: "+")
                .replacingOccurrences(of: "_", with: "/")),
              der.count == 44, der.starts(with: Self.prefix) else { throw XauCallError.invalidSignal }
        let peer = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: der.suffix(32))
        let shared = try secret.sharedSecretFromKeyAgreement(with: peer)
        // The original client uses dhBytes' directly as its AES-256 key.
        return try shared.withUnsafeBytes { bytes in
            guard bytes.count == 32, bytes.contains(where: { $0 != 0 }) else { throw XauCallError.invalidSignal }
            return SymmetricKey(data: bytes)
        }
    }
}

/// WebRTC calls these delegates on media threads. Never consult a global
/// current call. A late callback can only use its own immutable key.
final class XauCallFrames: NSObject, RTCFrameEncryptorDelegate, RTCFrameDecryptorDelegate {
    private let key: SymmetricKey
    private let encryptor = RTCFrameEncryptor(sizeChange: 28)
    private let decryptor = RTCFrameDecryptor(sizeChange: -28)

    init(_ key: SymmetricKey) {
        self.key = key
        super.init()
        encryptor.delegate = self
        decryptor.delegate = self
    }

    func install(_ mic: RTCRtpTransceiver) {
        mic.sender.setRtcFrameEncryptor(encryptor)
        mic.receiver.setRtcFrameDecryptor(decryptor)
    }

    func close() {
        encryptor.delegate = nil
        decryptor.delegate = nil
    }

    // WebRTCClient.swift + Simplex.Chat.Mobile.WebRTC: one clear Opus
    // byte, then ciphertext, 16-byte GCM tag, 12-byte random IV.
    func seal(_ frame: Data) throws -> Data {
        guard let first = frame.first else { throw XauCallError.invalidSignal }
        let box = try AES.GCM.seal(frame.dropFirst(), using: key)
        return Data([first]) + box.ciphertext + box.tag + Data(box.nonce)
    }

    func open(_ frame: Data) throws -> Data {
        guard frame.count >= 29, let first = frame.first else { throw XauCallError.invalidSignal }
        let iv = try AES.GCM.Nonce(data: frame.suffix(12))
        let box = try AES.GCM.SealedBox(nonce: iv, ciphertext: frame.dropFirst().dropLast(28),
                                       tag: frame.dropLast(12).suffix(16))
        return try Data([first]) + AES.GCM.open(box, using: key)
    }

    func frameEncryptor(_ encryptor: RTCFrameEncryptor, mediaType: RTCRtpMediaType,
                        withFrame frame: Data) -> Data? {
        guard mediaType == .audio else { return nil }
        return try? seal(frame)
    }

    func frameDecryptor(_ decryptor: RTCFrameDecryptor, mediaType: RTCRtpMediaType,
                        withFrame frame: Data) -> Data? {
        guard mediaType == .audio else { return nil }
        return try? open(frame)
    }
}
