// v1 serialization and authenticated header from XauXat 370,
// Shared/Model/XauXatCodeLockedContent.swift. See ios/NOTICE.md.
import CommonCrypto
import CryptoKit
import Foundation
import Security

enum XauCodeKind: String, Codable, CaseIterable, Sendable {
    case text, image, audio, video, file
}

struct XauCodePayload: Codable, Equatable, Sendable {
    let kind: XauCodeKind
    let body: Data
    let fileName: String?
    let mimeType: String?
    let caption: String?
    let duration: Int?

    init(kind: XauCodeKind, body: Data, fileName: String? = nil, mimeType: String? = nil,
         caption: String? = nil, duration: Int? = nil) {
        self.kind = kind
        self.body = body
        self.fileName = fileName
        self.mimeType = mimeType
        self.caption = caption
        self.duration = duration
    }

    init(text: String) { self.init(kind: .text, body: Data(text.utf8)) }
    var text: String? { kind == .text ? String(data: body, encoding: .utf8) : nil }

    fileprivate var valid: Bool {
        guard !body.isEmpty else { return false }
        if kind == .text {
            return text != nil && fileName == nil && mimeType == nil && caption == nil && duration == nil
        }
        if let fileName {
            guard !["", ".", ".."].contains(fileName), fileName.utf8.count <= 255,
                  fileName.rangeOfCharacter(from: .controlCharacters) == nil,
                  !fileName.contains("/"), !fileName.contains("\\") else { return false }
        }
        return (0...86_400).contains(duration ?? 0)
    }
}

struct XauCodeEnvelope: Sendable, Equatable {
    static let marker = "xauxat-code-lock:v1:"
    static let fileMarker = "xauxat-code-lock-file:v1:"
    static let fallback = "🔒 XauXat protected content. Update XauXat to unlock it."
    static let allowedAttemptLimits = 1...20
    static let maxTextBytes = 13_380
    static let maxFileBytes = 8 * 1024 * 1024
    private static let algorithm = "pbkdf2-sha256"
    private static let iterations = 210_000
    private static let saltSize = 16

    // Keep this wire representation private. All incoming data must pass
    // validation before it can select work factors or a local attempt policy.
    private struct Wire: Codable, Equatable, Sendable {
        let version: Int
        let kind: XauCodeKind
        let kdf: String
        let kdfIterations: Int
        let salt: Data
        let sealedPayload: Data
        let maxAttempts: Int?
        let destroyAfterMaxAttempts: Bool?
    }

    private let value: Wire
    var kind: XauCodeKind { value.kind }
    var maxAttempts: Int? { value.maxAttempts }
    var destroyAfterMaxAttempts: Bool { value.destroyAfterMaxAttempts == true }

    static func fileWireText(kind: XauCodeKind) -> String {
        "\(fallback)\n\(fileMarker)\(kind.rawValue)"
    }

    static func fileKind(fromWireText text: String) -> XauCodeKind? {
        guard text.utf8.count <= 256, text.hasPrefix(fallback),
              let range = text.range(of: fileMarker),
              text[..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines) == fallback,
              let kind = XauCodeKind(rawValue: text[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)),
              kind != .text else { return nil }
        return kind
    }

    static func fromWireText(_ text: String) throws -> Self {
        guard text.utf8.count <= maxTextBytes, let range = text.range(of: marker),
              text[..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines) == fallback,
              let data = Data(base64Encoded: String(text[range.upperBound...])) else {
            throw XauCodeError.invalidEnvelope
        }
        let envelope = try decode(data)
        guard envelope.kind == .text else { throw XauCodeError.invalidEnvelope }
        return envelope
    }

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= maxFileBytes, let value = try? JSONDecoder().decode(Wire.self, from: data),
              value.version == 1, value.kdf == algorithm, value.kdfIterations == iterations,
              value.salt.count == saltSize, value.sealedPayload.count > 28,
              value.maxAttempts.map(allowedAttemptLimits.contains) ?? true,
              value.destroyAfterMaxAttempts != true || value.maxAttempts != nil,
              data.count <= limit(for: value.kind) else { throw XauCodeError.invalidEnvelope }
        // The 370 writer omits a disabled destruction policy. Normalize an
        // explicit false to the same representation for local attempt tracking.
        return Self(value: Wire(version: 1, kind: value.kind, kdf: algorithm, kdfIterations: iterations,
                                salt: value.salt, sealedPayload: value.sealedPayload, maxAttempts: value.maxAttempts,
                                destroyAfterMaxAttempts: value.destroyAfterMaxAttempts == true ? true : nil))
    }

    private static func limit(for kind: XauCodeKind) -> Int {
        switch kind {
        case .text: return maxTextBytes
        case .image: return maxFileBytes - 16
        default: return maxFileBytes
        }
    }

    private static func canonical<Value: Encodable>(_ value: Value) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    func encoded() throws -> Data {
        let bytes = try Self.canonical(value)
        guard bytes.count <= Self.limit(for: kind) else { throw XauCodeError.tooLarge }
        return bytes
    }

    func wireText() throws -> String {
        guard kind == .text else { throw XauCodeError.invalidEnvelope }
        let wire = "\(Self.fallback)\n\(Self.marker)\(try encoded().base64EncodedString())"
        guard wire.utf8.count <= Self.maxTextBytes else { throw XauCodeError.tooLarge }
        return wire
    }

    static func seal(_ payload: XauCodePayload, code: String, maxAttempts: Int? = nil,
                     destroyAfterMaxAttempts: Bool = false) throws -> Self {
        guard (4...128).contains(code.utf8.count) else { throw XauCodeError.invalidCode }
        guard payload.body.count <= limit(for: payload.kind) else { throw XauCodeError.tooLarge }
        guard payload.valid, maxAttempts.map(allowedAttemptLimits.contains) ?? true,
              !destroyAfterMaxAttempts || maxAttempts != nil else { throw XauCodeError.invalidEnvelope }
        var salt = Data(count: saltSize)
        let result = salt.withUnsafeMutableBytes { bytes in
            SecRandomCopyBytes(kSecRandomDefault, saltSize, bytes.baseAddress!)
        }
        guard result == errSecSuccess else { throw XauCodeError.unavailable }
        let key = try derive(normalized(code), salt: salt)
        var content = try canonical(payload)
        defer { content.resetBytes(in: 0..<content.count) }
        let header = Self.header(kind: payload.kind, limit: maxAttempts, destroy: destroyAfterMaxAttempts)
        let sealed = try ChaChaPoly.seal(content, using: key, authenticating: header)
        let envelope = Self(value: Wire(version: 1, kind: payload.kind, kdf: algorithm, kdfIterations: iterations,
                                        salt: salt, sealedPayload: sealed.combined, maxAttempts: maxAttempts,
                                        destroyAfterMaxAttempts: destroyAfterMaxAttempts ? true : nil))
        if payload.kind == .text { _ = try envelope.wireText() }
        else { _ = try envelope.encoded() }
        return envelope
    }

    // Only the account-scoped attempt store issues a verification attempt.
    func open(_ attempt: XauCodeAccess.Attempt) throws -> XauCodePayload {
        let key = try Self.derive(attempt.code, salt: value.salt)
        let header = Self.header(kind: kind, limit: maxAttempts, destroy: destroyAfterMaxAttempts)
        let box = try ChaChaPoly.SealedBox(combined: value.sealedPayload)
        var clear = try ChaChaPoly.open(box, using: key, authenticating: header)
        defer { clear.resetBytes(in: 0..<clear.count) }
        guard let payload = try? JSONDecoder().decode(XauCodePayload.self, from: clear),
              payload.kind == kind, payload.valid else { throw XauCodeError.invalidEnvelope }
        return payload
    }

    static func normalized(_ code: String) throws -> String {
        let result = code.precomposedStringWithCanonicalMapping
        guard !result.isEmpty, result.utf8.count <= 128 else { throw XauCodeError.invalidCode }
        return result
    }

    private static func header(kind: XauCodeKind, limit: Int?, destroy: Bool) -> Data {
        let attempts = limit.map { "|maxAttempts:\($0)" } ?? ""
        let policy = destroy ? "|destroyAfterMaxAttempts:true" : ""
        return Data("xauxat.code-lock|1|\(kind.rawValue)|\(algorithm)|\(iterations)\(attempts)\(policy)".utf8)
    }

    private static func derive(_ code: String, salt: Data) throws -> SymmetricKey {
        var bytes = [UInt8](repeating: 0, count: 32)
        defer { _ = bytes.withUnsafeMutableBytes { $0.initializeMemory(as: UInt8.self, repeating: 0) } }
        let status = salt.withUnsafeBytes { source in
            code.withCString { chars in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), chars, code.utf8.count,
                                     source.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                     CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(iterations), &bytes, 32)
            }
        }
        guard status == kCCSuccess else { throw XauCodeError.unavailable }
        return SymmetricKey(data: bytes)
    }
}
