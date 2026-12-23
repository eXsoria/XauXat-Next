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

    @MainActor static func encode(_ crop: UIImage, budget: Int = limit) -> Self? {
        guard crop.size.width > 0, crop.size.height > 0, budget > prefix.utf8.count, budget <= limit else { return nil }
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
                      jpeg.count <= (budget - prefix.utf8.count) / 4 * 3 else { continue }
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
    var revision: UUID?
    var destinations: Set<DirectIdentity> = []
    var awaitingPreviousName: Set<DirectIdentity> = []
    var details = ProfileDetails()

    func command(for id: UUID) -> [String: String]? {
        guard account == id, details.fits(image: photo?.dataURL) else { return nil }
        var command = ["op": "profile", "name": name]
        command["image"] = photo?.dataURL
        details.add(to: &command)
        return command
    }

    static func pairing(name: String, account: UUID?, profile: Self?) -> [String: String] {
        var fields = ["name": name]
        if let profile, profile.account == account, ProfileName.same(profile.name, name),
           profile.details.fits(image: profile.photo?.dataURL) {
            fields["image"] = profile.photo?.dataURL
            profile.details.add(to: &fields)
        } else {
            fields["sharing"] = "private"
        }
        return fields
    }

    static func disclosure(for fields: [String: String], accepting: Bool) -> String {
        let name = fields["name"] ?? ""
        guard ProfileName.valid(name) else {
            return "Corrige o nome do teu perfil em Definições antes de adicionar este contacto."
        }
        var shared = fields["image"] == nil
            ? "o teu nome, \(name)"
            : "o teu nome, \(name), e a tua fotografia de perfil"
        let details = ProfileDetails.received(bio: fields["bio"], description: fields["description"])
        if !details.isEmpty {
            shared = "o teu nome «\(name)»" + (fields["image"] == nil ? "" : ", a tua fotografia") +
                " e " + details.sharedFields
        }
        return accepting ? "Ao aceitar, partilhas \(shared)." : "O contacto vai ver \(shared)."
    }

    static func authorized(_ command: [String: String], approved: [String: String]?) -> Bool {
        guard let approved else {
            return command["image"] == nil && command["bio"] == nil && command["description"] == nil
        }
        guard command["name"] != nil, command.count == approved.count else { return false }
        return command.allSatisfy { field, value in
            approved[field].map { ProfileName.same(value, $0) } == true
        }
    }

    // Missing publication means the file did not open. A blank draft then
    // says nothing about the previous photo. Require a separate decision
    // and reject that decision if the user has since selected another image.
    static func canSave(_ draft: ProfilePhoto?, current: Self?, removeUnreadable: Bool = false) -> Bool {
        if removeUnreadable { return current == nil && draft == nil }
        return draft != current?.photo
    }
}

/// ProfileStore serializes all reads, edits and checkpoints. Photo and
/// personalization have separate locations, limits and file subkeys.
private struct ProfileLocalFile: Sendable {
    enum Failure: Error { case unavailable }
    enum Kind: String, Sendable { case photo, theme }
    let account: UUID
    let kind: Kind
    private let key: SymmetricKey
    private let context: Data

    init(_ kind: Kind, account: UUID, key: SymmetricKey, salt: Data) {
        self.account = account
        self.kind = kind
        let scope = Data("pt.exsoria.xauxat.next.\(kind.rawValue).v1/\(account.uuidString)".utf8)
        context = scope
        self.key = HKDF<SHA256>.deriveKey(inputKeyMaterial: key, salt: salt, info: scope, outputByteCount: 32)
    }

    func location() throws -> URL {
        let manager = FileManager.default
        let support = try manager.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                      appropriateFor: nil, create: true)
        let area: XauBackupPackage.Area = kind == .photo ? .photo : .theme
        var root = support.appendingPathComponent(area.rawValue, isDirectory: true)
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

    func contents() throws -> Data? {
        let url = try location()
        let info: URLResourceValues
        do {
            info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        }
        let limit = kind == .photo ? ProfileDelivery.maxBytes : ConversationTheme.recordLimit
        guard info.isRegularFile == true, info.isSymbolicLink == false, let size = info.fileSize,
              (28...limit + 28).contains(size) else { throw Failure.unavailable }
        let box = try AES.GCM.SealedBox(combined: Data(contentsOf: url))
        return try AES.GCM.open(box, using: key, authenticating: context)
    }

    func protect(_ bytes: Data) throws {
        guard let encrypted = try AES.GCM.seal(bytes, using: key, authenticating: context).combined else {
            throw Failure.unavailable
        }
        try encrypted.write(to: location(), options: [.atomic, .completeFileProtection])
    }
}

struct ProfileThemeFile: Sendable {
    private let file: ProfileLocalFile

    init(account: UUID, key: SymmetricKey, salt: Data) {
        file = ProfileLocalFile(.theme, account: account, key: key, salt: salt)
    }

    func read() throws -> ConversationTheme {
        guard var bytes = try file.contents() else { return ConversationTheme() }
        defer { bytes.resetBytes(in: 0..<bytes.count) }
        return try ConversationTheme.decode(bytes)
    }

    func save(_ value: ConversationTheme, replacing expected: ConversationTheme, permit: ProfilePermit) throws {
        try permit.check()
        guard try read() == expected else { throw ConversationTheme.Failure.changed }
        var bytes = try value.encoded()
        defer { bytes.resetBytes(in: 0..<bytes.count) }
        try Task.checkCancellation()
        try permit.check()
        if value == ConversationTheme() {
            if expected != value { try FileManager.default.removeItem(at: file.location()) }
        } else {
            try file.protect(bytes)
        }
    }
}

/// One confirmed edit holds the display name and progress per destination.
struct ProfilePhotoFile: Sendable {
    private typealias Failure = ProfileLocalFile.Failure
    private let file: ProfileLocalFile
    private static let tag = Data("XauProfile.v2\n".utf8)
    private static let detailsTag = Data("XauProfile.v3\n".utf8)
    var account: UUID { file.account }

    init(account: UUID, key: SymmetricKey, salt: Data) {
        file = ProfileLocalFile(.photo, account: account, key: key, salt: salt)
    }

    func location() throws -> URL { try file.location() }
    private func contents() throws -> Data { try file.contents() ?? Data() }

    private func decode(_ bytes: Data) throws -> ProfileDelivery {
        guard bytes.starts(with: Self.tag) || bytes.starts(with: Self.detailsTag) else { throw Failure.unavailable }
        let state = try JSONDecoder().decode(ProfileDelivery.self, from: bytes.dropFirst(Self.tag.count))
        guard state.account == account else { throw Failure.unavailable }
        return state
    }

    private func load(name: String) throws -> (ProfilePublication, ProfileDelivery?) {
        let bytes = try contents()
        if bytes.starts(with: Self.tag) || bytes.starts(with: Self.detailsTag) {
            let state = try decode(bytes)
            return (try state.publication(for: account), state)
        }
        if bytes.isEmpty { return (ProfilePublication(account: account, name: name, photo: nil), nil) }
        guard let value = String(data: bytes, encoding: .utf8), let photo = ProfilePhoto(dataURL: value) else {
            throw Failure.unavailable
        }
        return (ProfilePublication(account: account, name: name, photo: photo), nil)
    }

    func read(name: String) throws -> ProfilePublication {
        try load(name: name).0
    }

    func save(_ edit: ProfileEdit, permit: ProfilePermit) throws -> ProfilePublication {
        guard edit.account == account, edit.valid else { throw Failure.unavailable }
        let current = try? load(name: edit.previousName)
        guard edit.matches(current?.0) else { throw Failure.unavailable }
        let next = try ProfileDelivery(edit, replacing: current?.1)
        let publication = try next.publication(for: account)
        try Task.checkCancellation()
        try permit.check()
        try checkpoint(next)
        return publication
    }

    func advance(revision: UUID, identity: DirectIdentity, legacy: Bool,
                 perform: ([String: String]) throws -> Void) throws -> ProfileDelivery.Outcome {
        var state = try decode(contents())
        guard state.revision == revision else { return .complete }
        return try state.advance(identity: identity, legacy: legacy, perform: perform, checkpoint: checkpoint)
    }

    func discard(_ retired: Set<DirectIdentity>, revision: UUID, permit: ProfilePermit) throws {
        var state = try decode(contents())
        guard state.revision == revision, !state.destinations.isDisjoint(with: retired) else { return }
        state.discard(retired)
        try permit.check()
        try checkpoint(state)
    }

    private func checkpoint(_ state: ProfileDelivery) throws {
        let tag = state.includesDetails ? Self.detailsTag : Self.tag
        let bytes = tag + (try JSONEncoder().encode(state))
        guard bytes.count <= ProfileDelivery.maxBytes else { throw Failure.unavailable }
        try file.protect(bytes)
    }

    // Generate a genuine previous-format file in upgrade tests.
    func write(_ photo: ProfilePhoto?) throws {
        try file.protect(Data((photo?.dataURL ?? "").utf8))
    }
}
