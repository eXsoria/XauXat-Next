import CryptoKit
import Foundation

/// The receiving installation creates the random transfer code. It stays
/// in its device-only Keychain. The sender only needs it while sealing.
enum XauBackupSeal {
    static func seal(_ package: XauBackupPackage, code: UUID) throws -> Data {
        var bytes = try package.encoded()
        defer { bytes.resetBytes(in: 0..<bytes.count) }
        let salt = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
        let header = XauBackupPackage.header + salt
        let key = try ProfileIdentities.key(code.uuidString, salt: salt)
        try Task.checkCancellation()
        guard let combined = try AES.GCM.seal(bytes, using: key, authenticating: header).combined,
              combined.count <= XauBackupPackage.maxArchive - header.count else {
            throw XauBackupIssue.tooLarge
        }
        return header + combined
    }

    static func open(_ archive: Data, code: UUID) throws -> XauBackupPackage {
        let prefix = XauBackupPackage.header
        let length = prefix.count + 16
        guard archive.count <= XauBackupPackage.maxArchive, archive.count > length + 28,
              archive.starts(with: prefix) else { throw XauBackupIssue.invalid }
        let header = archive.prefix(length)
        let key = try ProfileIdentities.key(code.uuidString, salt: Data(header.suffix(16)))
        try Task.checkCancellation()
        guard let box = try? AES.GCM.SealedBox(combined: archive.dropFirst(length)),
              var bytes = try? AES.GCM.open(box, using: key, authenticating: header) else {
            throw XauBackupIssue.invalid
        }
        defer { bytes.resetBytes(in: 0..<bytes.count) }
        return try XauBackupPackage.read(bytes)
    }
}
