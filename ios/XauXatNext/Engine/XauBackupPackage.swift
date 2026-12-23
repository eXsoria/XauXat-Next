import Foundation

enum XauBackupIssue: Error {
    case invalid, tooLarge, incomplete, space, unavailable, occupied, unsupported, interrupted
    case protected, pause, services, duress
}

struct XauBackupReceipt: Codable, Equatable, Sendable {
    let id: UUID
    let digest: Data
}

/// All selectors, account data, keys and file contents live inside the
/// authenticated payload. There are no free-form Keychain service names
/// or absolute paths in the format.
struct XauBackupPackage: Codable, Equatable, Sendable {
    enum Service: String, Codable, CaseIterable, Sendable {
        case index = "index.v3"
        case paired = "paired.v3"
        case incognito = "incognito.v1"
        case marker = "read-marker.v1"
        case mute = "conversation-mute.v1"
        case lock = "conversation-lock.v1"
        case archive = "group-archive.v1"
        case vault = "personal-vault.v1"
        case attempts = "content-attempts.v1"
    }

    enum Area: String, Codable, CaseIterable, Sendable {
        case paired = "XauPaired"
        case vault = "XauPersonalVaults"
        case photo = "XauProfilePhotos"
        case theme = "XauProfileThemes"
        case expressions = "XauExpressions"
    }

    struct Credential: Codable, Equatable, Sendable {
        let service: Service
        let account: String
        let data: Data
        var marker: Data?
    }

    struct File: Codable, Equatable, Sendable {
        let area: Area
        let path: String
        let data: Data
    }

    let id: UUID
    let owners: [UUID]
    let profile: Data
    let credentials: [Credential]
    let files: [File]

    static let maxBytes = 64 * 1024 * 1024
    static let maxCount = 4096
    static let maxArchive = maxBytes + 4 * 1024 * 1024
    static let header = Data("XauXat-Next/transfer/v1\n".utf8)

    static func safePath(_ path: String) -> Bool {
        guard path.utf8.count <= 256 else { return false }
        let pieces = path.split(separator: "/", omittingEmptySubsequences: false)
        return (1...6).contains(pieces.count) && pieces.allSatisfy {
            !$0.isEmpty && $0.first != "." && $0.utf8.count <= 128 &&
                $0.utf8.allSatisfy { ascii($0) || $0 == 45 || $0 == 46 || $0 == 95 }
        }
    }

    private static func ascii(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
    }

    func validate() throws {
        guard owners.count <= Self.maxCount, credentials.count + files.count <= Self.maxCount else {
            throw XauBackupIssue.tooLarge
        }
        guard !owners.isEmpty, Set(owners).count == owners.count,
              !profile.isEmpty, profile.count <= 1_048_576 else { throw XauBackupIssue.incomplete }
        var count = profile.count
        var keys = Set<String>()
        var paths = Set<String>()
        var paired = Set<String>()
        var committed = Set<String>()
        for credential in credentials {
            guard !credential.account.isEmpty, credential.account.utf8.count <= 128,
                  credential.account.utf8.allSatisfy({ Self.ascii($0) || [43, 45, 46, 47, 61].contains($0) }),
                  keys.insert("\(credential.service.rawValue)/\(credential.account)").inserted,
                  !credential.data.isEmpty else { throw XauBackupIssue.invalid }
            if credential.service == .paired {
                guard credential.data.count == 32, credential.marker == Data([0]) || credential.marker == Data([1]) else {
                    throw XauBackupIssue.incomplete
                }
                paired.insert(credential.account)
                if credential.marker == Data([1]) { committed.insert(credential.account) }
            } else if let marker = credential.marker {
                guard [.lock, .attempts].contains(credential.service), marker.count == 32 else {
                    throw XauBackupIssue.invalid
                }
            }
            guard credential.data.count <= Self.maxBytes - count else { throw XauBackupIssue.tooLarge }
            count += credential.data.count
        }
        for file in files {
            guard Self.safePath(file.path), !file.data.isEmpty,
                  paths.insert("\(file.area.rawValue)/\(file.path.lowercased())").inserted else {
                throw XauBackupIssue.invalid
            }
            guard file.data.count <= Self.maxBytes - count else { throw XauBackupIssue.tooLarge }
            count += file.data.count
            if file.area == .paired {
                let path = file.path.split(separator: "/")
                guard path.count >= 2, paired.contains(String(path[0])) else { throw XauBackupIssue.incomplete }
                if path.count == 2, path[1] == "current" { committed.remove(String(path[0])) }
            }
        }
        // A committed direct history or catalogue needs its own exact root
        // journal. A nested group/current cannot satisfy this invariant.
        // Marker zero also covers a crash just before finishCreation().
        guard committed.isEmpty else { throw XauBackupIssue.incomplete }
    }

    func encoded() throws -> Data {
        try validate()
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(self)
        guard data.count <= Self.maxArchive - Self.header.count - 44 else { throw XauBackupIssue.tooLarge }
        return data
    }

    static func read(_ bytes: Data) throws -> Self {
        guard bytes.count <= maxArchive, bytes.starts(with: Data("bplist00".utf8)),
              let result = try? PropertyListDecoder().decode(Self.self, from: bytes) else {
            throw XauBackupIssue.invalid
        }
        try result.validate()
        return result
    }
}
