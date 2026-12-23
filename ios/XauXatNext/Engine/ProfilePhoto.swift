import CoreGraphics
import CryptoKit
import Foundation
import UIKit

/// One local rendering for both hybrid confirmations and later x.info
/// updates. Always re-render the selected crop before encoding. Do not retain
/// the camera original, EXIF data, coordinates, file name or asset identifier.
struct ProfilePhoto: Equatable, Sendable {
    // Inside the legacy 12,500-character ceiling, including enough room for
    // the uncompressed duplex queue and a maximally JSON-escaped name.
    static let limit = 10_400
    private static let prefix = "data:image/jpg;base64,"
    let dataURL: String
    let thumbnail: CGImage

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.dataURL == rhs.dataURL }

    init?(dataURL: String) {
        guard dataURL.utf8.count <= Self.limit, dataURL.hasPrefix(Self.prefix),
              let image = ContactPhoto.decode(dataURL), image.width == image.height else { return nil }
        self.dataURL = dataURL
        thumbnail = image
    }

    @MainActor static func encode(_ crop: UIImage) -> Self? {
        guard crop.size.width > 0, crop.size.height > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        for side: CGFloat in [300, 240, 192, 144, 96, 64] {
            let size = CGSize(width: side, height: side)
            let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
                context.cgContext.setFillColor(UIColor.black.cgColor)
                context.cgContext.fill(CGRect(origin: .zero, size: size))
                crop.draw(in: CGRect(origin: .zero, size: size))
            }
            for quality: CGFloat in [0.85, 0.68, 0.50] {
                guard let jpeg = image.jpegData(compressionQuality: quality),
                      jpeg.count <= (limit - prefix.utf8.count) / 4 * 3 else { continue }
                if let result = Self(dataURL: prefix + jpeg.base64EncodedString()) { return result }
            }
        }
        return nil
    }
}

/// Publication is explicitly scoped to the currently unlocked account.
/// A custom identity gets neither its image nor future account updates.
struct ProfilePublication: Sendable, Equatable {
    let account: UUID
    let name: String
    let photo: ProfilePhoto?

    func command(for id: UUID) -> [String: String]? {
        guard account == id else { return nil }
        var command = ["op": "profile", "name": name]
        command["image"] = photo?.dataURL
        return command
    }

    static func pairing(name: String, account: UUID?, profile: Self?) -> [String: String] {
        var fields = ["name": name]
        if let profile, profile.account == account, profile.name == name {
            fields["image"] = profile.photo?.dataURL
        } else {
            fields["sharing"] = "private"
        }
        return fields
    }

    static func disclosure(for fields: [String: String], accepting: Bool) -> String {
        let name = fields["name"] ?? ""
        let shared = fields["image"] == nil
            ? "o teu nome, \(name)"
            : "o teu nome, \(name), e a tua fotografia de perfil"
        return accepting ? "Ao aceitar, partilhas \(shared)." : "O contacto vai ver \(shared)."
    }

    // Missing publication means the file did not open. A blank draft then
    // says nothing about the previous photo. Require a separate decision
    // and reject that decision if the user has since selected another image.
    static func canSave(_ draft: ProfilePhoto?, current: Self?, removeUnreadable: Bool = false) -> Bool {
        if removeUnreadable { return current == nil && draft == nil }
        return draft != current?.photo
    }
}

/// Keep the large image out of the Keychain profile item. The unlocked
/// session retains only a file-specific subkey, never the PIN or profile key.
/// ProfileStore serializes file operations with unlock and re-approval.
struct ProfilePhotoFile: Sendable {
    enum Failure: Error { case unavailable }
    let account: UUID
    private let key: SymmetricKey
    private let context: Data

    init(account: UUID, key: SymmetricKey, salt: Data) {
        self.account = account
        let scope = Data("pt.exsoria.xauxat.next.photo.v1/\(account.uuidString)".utf8)
        context = scope
        self.key = HKDF<SHA256>.deriveKey(inputKeyMaterial: key, salt: salt, info: scope, outputByteCount: 32)
    }

    func location() throws -> URL {
        let manager = FileManager.default
        let support = try manager.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                      appropriateFor: nil, create: true)
        var root = support.appendingPathComponent("XauProfilePhotos", isDirectory: true)
        if !manager.fileExists(atPath: root.path) {
            try manager.createDirectory(at: root, withIntermediateDirectories: false,
                                        attributes: [.protectionKey: FileProtectionType.complete])
        }
        let info = try root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard info.isDirectory == true, info.isSymbolicLink == false else { throw Failure.unavailable }
        try manager.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: root.path)
        var policy = URLResourceValues()
        policy.isExcludedFromBackup = true
        try root.setResourceValues(policy)
        root.removeAllCachedResourceValues()
        guard try root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true else {
            throw Failure.unavailable
        }
        return root.appendingPathComponent(account.uuidString)
    }

    func read(name: String) throws -> ProfilePublication {
        let url = try location()
        let empty = ProfilePublication(account: account, name: name, photo: nil)
        let info: URLResourceValues
        do {
            info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            // Profiles created before photos were supported have no file.
            return empty
        }
        guard info.isRegularFile == true, info.isSymbolicLink == false, let size = info.fileSize,
              (28...ProfilePhoto.limit + 28).contains(size) else { throw Failure.unavailable }
        let box = try AES.GCM.SealedBox(combined: Data(contentsOf: url))
        let bytes = try AES.GCM.open(box, using: key, authenticating: context)
        if bytes.isEmpty { return empty }
        guard let value = String(data: bytes, encoding: .utf8), let photo = ProfilePhoto(dataURL: value) else {
            throw Failure.unavailable
        }
        return ProfilePublication(account: account, name: name, photo: photo)
    }

    func write(_ photo: ProfilePhoto?) throws {
        let bytes = Data((photo?.dataURL ?? "").utf8)
        guard let encrypted = try AES.GCM.seal(bytes, using: key, authenticating: context).combined else {
            throw Failure.unavailable
        }
        try encrypted.write(to: location(), options: [.atomic, .completeFileProtection])
    }
}
