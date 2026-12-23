import CryptoKit
import Foundation
import Security

extension PersonalVault {
    struct Scope: Sendable {
        let owner: UUID
        let account: ProfilePermit
        let view = ProfilePermit()

        func check() throws {
            try Task.checkCancellation()
            try account.check()
            try view.check()
        }
    }

    struct Session: Sendable {
        let scope: Scope
        fileprivate let key: SymmetricKey
        fileprivate(set) var header: Header
        fileprivate(set) var document: Document
    }

    /// Settings can change only the key wrapper of the vault that was just
    /// unlocked. They never receive a timeline, note text or attachment keys.
    struct LockAuthorization: Sendable {
        fileprivate let scope: Scope
        fileprivate let key: SymmetricKey
        fileprivate let header: Header
    }

    struct ClearAuthorization: Sendable {
        fileprivate let proof: LockAuthorization
        fileprivate let selection: UUID
        fileprivate let version: UUID
        var header: Header { proof.header }
    }
}

/// Keep names and wrapped keys in the non-synchronising device Keychain.
/// A separate encrypted file holds each set of notes and attachment keys.
/// File bodies stay encrypted and are read only as needed. The actor never
/// retains a key or a decrypted document between operations.
actor VaultStore {
    static let shared = VaultStore()
    typealias Scope = PersonalVault.Scope
    typealias Session = PersonalVault.Session
    typealias Header = PersonalVault.Header
    typealias Document = PersonalVault.Document
    typealias Failure = PersonalVault.Failure

    private struct Entry: Codable {
        var header: Header
        var envelope: ProfilePINRecord
    }

    private func query(_ owner: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "pt.exsoria.xauxat.next.personal-vault.v1",
         kSecAttrAccount as String: owner.uuidString,
         kSecAttrSynchronizable as String: false]
    }

    private func load(_ owner: UUID) throws -> [Entry] {
        var item = query(owner)
        item[kSecReturnData as String] = true
        var value: CFTypeRef?
        let status = SecItemCopyMatching(item as CFDictionary, &value)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let bytes = value as? Data else { throw Failure.unavailable }
        let entries = try JSONDecoder().decode([Entry].self, from: bytes)
        guard !entries.isEmpty, entries.allSatisfy({
            $0.header.valid && $0.envelope.valid && $0.envelope.sealed.count == 60 &&
                $0.envelope.biometric == nil
        }), Set(entries.map(\.header.id)).count == entries.count else { throw Failure.unavailable }
        return entries
    }

    private func store(_ entries: [Entry], scope: Scope, initial: Bool = false) throws {
        let bytes = try JSONEncoder().encode(entries)
        try scope.check()
        var item = query(scope.owner)
        let status: OSStatus
        if initial {
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            item[kSecValueData as String] = bytes
            status = SecItemAdd(item as CFDictionary, nil)
        } else {
            status = SecItemUpdate(item as CFDictionary, [kSecValueData as String: bytes] as CFDictionary)
        }
        guard status == errSecSuccess else { throw Failure.unavailable }
    }

    func headers(_ scope: Scope) throws -> [Header] {
        try scope.check()
        return try load(scope.owner).map(\.header)
    }

    private func location(_ owner: UUID, _ id: UUID, creating: Bool = false) throws -> URL {
        let manager = FileManager.default
        let support = try manager.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                      appropriateFor: nil, create: creating)
        var root = support.appendingPathComponent("XauPersonalVaults", isDirectory: true)
        if creating && !manager.fileExists(atPath: root.path) {
            try manager.createDirectory(at: root, withIntermediateDirectories: false,
                                        attributes: [.protectionKey: FileProtectionType.complete])
        }
        let info = try root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard info.isDirectory == true, info.isSymbolicLink == false else { throw Failure.unavailable }
        if creating {
            var policy = URLResourceValues()
            policy.isExcludedFromBackup = true
            try root.setResourceValues(policy)
            root.removeAllCachedResourceValues()
        }
        guard try root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true else {
            throw Failure.unavailable
        }
        let name = SHA256.hash(data: context(owner, id)).map { String(format: "%02x", $0) }.joined()
        return root.appendingPathComponent(name)
    }

    private func context(_ owner: UUID, _ id: UUID) -> Data {
        Data("pt.exsoria.xauxat.next.personal-vault.v1/\(owner)/\(id)".utf8)
    }

    private func envelope(key: SymmetricKey, scope: Scope, id: UUID,
                          authority: XauProfile.VaultAuthority, pin: String?) throws -> ProfilePINRecord {
        let salt = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
        let wrapper = try authority.wrappingKey(owner: scope.owner, vault: id, salt: salt, separate: pin)
        var bytes = key.withUnsafeBytes { Data($0) }
        defer { bytes.resetBytes(in: 0..<bytes.count) }
        guard let sealed = try AES.GCM.seal(bytes, using: wrapper, authenticating: context(scope.owner, id)).combined
        else { throw Failure.unavailable }
        return ProfilePINRecord(salt: salt, sealed: sealed)
    }

    private func notes(_ scope: Scope, id: UUID, key: SymmetricKey) throws -> Document {
        let path = try location(scope.owner, id)
        let info = try path.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink == false,
              let size = info.fileSize, size > 0, size <= Self.maximum else { throw Failure.unavailable }
        let box = try AES.GCM.SealedBox(combined: Data(contentsOf: path))
        var clear = try AES.GCM.open(box, using: key, authenticating: context(scope.owner, id))
        defer { clear.resetBytes(in: 0..<clear.count) }
        let result = try JSONDecoder().decode(Document.self, from: clear)
        guard result.matches(owner: scope.owner, id: id) else { throw Failure.unavailable }
        return result
    }

    private static let maximum = 16 * 1024 * 1024

    private func write(_ session: Session, creating: Bool = false) throws -> URL {
        let scope = session.scope
        let id = session.header.id
        let path = try location(scope.owner, id, creating: creating)
        var clear = try JSONEncoder().encode(session.document)
        defer { clear.resetBytes(in: 0..<clear.count) }
        guard clear.count <= Self.maximum - 28, let bytes = try AES.GCM.seal(
            clear, using: session.key, authenticating: context(scope.owner, id)
        ).combined else { throw Failure.invalid }
        try scope.check()
        if creating {
            // Until the Keychain commit, a new file is only unreachable ciphertext.
            try bytes.write(to: path, options: [.withoutOverwriting, .completeFileProtection])
        } else {
            try bytes.write(to: path, options: [.atomic, .completeFileProtection])
        }
        return path
    }

    func create(_ scope: Scope, id: UUID, previous: [Header], authority: XauProfile.VaultAuthority,
                pin: String?) throws -> Session {
        try scope.check()
        var entries = try load(scope.owner)
        guard entries.map(\.header) == previous, !previous.contains(where: { $0.id == id }),
              PersonalVault.Plan.current.canCreate(existing: entries.count) else { throw Failure.stale }
        let name = entries.isEmpty ? "Cofre" : "Cofre \(entries.count + 1)"
        let header = Header(id: id, title: name, method: pin == nil ? .app : .separate)
        let session = Session(scope: scope, key: SymmetricKey(size: .bits256), header: header,
                              document: Document(owner: scope.owner, vault: id))
        let wrapper = try envelope(key: session.key, scope: scope, id: id, authority: authority, pin: pin)
        entries.append(Entry(header: header, envelope: wrapper))
        let path = try write(session, creating: true)
        do {
            try store(entries, scope: scope, initial: previous.isEmpty)
        } catch {
            // This call created the private file without overwriting an existing one.
            try? FileManager.default.removeItem(at: path)
            throw error
        }
        return session
    }

    func pinStatus(_ scope: Scope, header: Header) throws -> (PINStatus, ProfilePINRecord.Delay?) {
        try scope.check()
        var entries = try load(scope.owner)
        guard header.method == .separate, let i = entries.firstIndex(where: { $0.header == header })
        else { throw Failure.stale }
        let previous = entries[i].envelope
        let status = entries[i].envelope.status(at: .now)
        if entries[i].envelope != previous { try store(entries, scope: scope) }
        return (status, entries[i].envelope.delay)
    }

    func authorizeLock(_ scope: Scope, header: Header, authority: XauProfile.VaultAuthority? = nil,
                       pin: String? = nil) throws -> PersonalVault.LockAuthorization {
        try scope.check()
        var entries = try load(scope.owner)
        guard let i = entries.firstIndex(where: { $0.header == header }) else { throw Failure.stale }
        let initial = entries[i].envelope
        let wrapper: SymmetricKey
        var denied: PINStatus?
        switch header.method {
        case .app:
            guard let authority else { throw Failure.unavailable }
            wrapper = try authority.wrappingKey(owner: scope.owner, vault: header.id, salt: initial.salt, separate: nil)
        case .separate:
            guard let pin else { throw Failure.unavailable }
            let now = PINClock.now
            denied = entries[i].envelope.reserve(at: now)
            if entries[i].envelope != initial { try store(entries, scope: scope) }
            guard denied != nil else { throw Failure.rejected(entries[i].envelope.status(at: now)) }
            wrapper = try XauProfile.conversationKey(pin, salt: initial.salt)
        }
        try scope.check()
        let box = try AES.GCM.SealedBox(combined: initial.sealed)
        guard var raw = try? AES.GCM.open(box, using: wrapper, authenticating: context(scope.owner, header.id)) else {
            if let denied { throw Failure.rejected(denied) }
            throw Failure.unavailable
        }
        defer { raw.resetBytes(in: 0..<raw.count) }
        let key = SymmetricKey(data: raw)
        if header.method == .separate {
            entries[i].envelope = ProfilePINRecord(salt: initial.salt, sealed: initial.sealed)
            try store(entries, scope: scope)
        }
        try scope.check()
        return PersonalVault.LockAuthorization(scope: scope, key: key, header: header)
    }

    func open(_ scope: Scope, header: Header, authority: XauProfile.VaultAuthority? = nil,
              pin: String? = nil) throws -> Session {
        let key = try authorizeLock(scope, header: header, authority: authority, pin: pin).key
        let document = try notes(scope, id: header.id, key: key)
        try scope.check()
        // A crash between the body and manifest commits can leave an
        // unreachable sealed file. Only a successfully opened vault can
        // discard its own unreferenced bodies.
        if let files = try? bodies(owner: scope.owner, id: header.id) {
            let current = Set(document.notes.compactMap { $0.attachment == nil ? nil : $0.id })
            for (note, path) in files where !current.contains(note) {
                try scope.check()
                try? FileManager.default.removeItem(at: path)
            }
        }
        return Session(scope: scope, key: key, header: header, document: document)
    }

    func authorizeClear(_ scope: Scope, selection: PersonalVault.Selection, header: Header,
                        authority: XauProfile.VaultAuthority?, pin: String?) throws -> PersonalVault.ClearAuthorization {
        guard selection.owner == scope.owner, selection.targets.contains(header),
              try headers(scope) == selection.previous else { throw Failure.stale }
        let proof = try authorizeLock(scope, header: header, authority: authority, pin: pin)
        // Do not open a timeline or remove files while assembling consent.
        let version = try notes(scope, id: header.id, key: proof.key).version
        try scope.check()
        return .init(proof: proof, selection: selection.id, version: version)
    }

    func clear(_ scope: Scope, selection: PersonalVault.Selection,
               authorized: [PersonalVault.ClearAuthorization], at index: Int) throws {
        guard scope.owner == selection.owner, authorized.indices.contains(index),
              authorized.map(\.header) == selection.targets, authorized.allSatisfy({
                  $0.selection == selection.id && $0.proof.scope.owner == scope.owner &&
                  $0.proof.scope.view === scope.view && $0.proof.scope.account === scope.account
              }), try headers(scope) == selection.previous else { throw Failure.stale }
        let item = authorized[index]
        let document = try notes(scope, id: item.header.id, key: item.proof.key)
        guard document.version == item.version else { throw Failure.stale }
        guard !document.notes.isEmpty else { return }
        let session = Session(scope: scope, key: item.proof.key, header: item.header, document: document)
        _ = try mutate(session, .delete(document.notes))
    }

    private func checked(_ session: Session) throws -> [Header] {
        let scope = session.scope
        let all = try headers(scope)
        guard all.contains(session.header),
              try notes(scope, id: session.header.id, key: session.key).version == session.document.version
        else { throw Failure.stale }
        return all
    }

    func mutate(_ session: Session, _ change: PersonalVault.Mutation) throws -> Session {
        let all = try checked(session)
        if case .save(nil, _) = change {
            try PersonalVault.Plan.current.checkAddition(primary: all.first == session.header, accountFiles: 0, file: false)
        }
        var next = session
        try next.document.apply(change)
        let manifest = try write(next)
        if case let .delete(targets) = change {
            // The manifest commit has already dropped the selected file keys.
            for note in targets where note.attachment != nil {
                try? FileManager.default.removeItem(at: manifest.appendingPathExtension(note.id.uuidString))
            }
        }
        return next
    }

    private func bodies(owner: UUID, id: UUID) throws -> [(UUID, URL)] {
        let manifest = try location(owner, id)
        let files = try FileManager.default.contentsOfDirectory(at: manifest.deletingLastPathComponent(),
                                                               includingPropertiesForKeys: nil)
        return files.compactMap { url in
            guard let note = UUID(uuidString: url.pathExtension),
                  url.lastPathComponent == manifest.lastPathComponent + "." + note.uuidString else { return nil }
            return (note, url)
        }
    }

    private func fileContext(_ session: Session, _ note: UUID) -> Data {
        context(session.scope.owner, session.header.id) + Data("/file/\(note)".utf8)
    }

    func addFile(_ session: Session, picked: XauPickedAttachment, caption: String) throws -> Session {
        let all = try checked(session)
        let owner = session.scope.owner
        if PersonalVault.Plan.current == .free {
            // Count sealed bodies across this account without opening any
            // other vault. No suspension between quota check and commit.
            var count = 0
            for header in all { count += try bodies(owner: owner, id: header.id).count }
            try PersonalVault.Plan.free.checkAddition(primary: all.first == session.header, accountFiles: count, file: true)
        }
        guard picked.kind == "image" || picked.kind == "file" else { throw Failure.invalid }
        var next = session
        let key = SymmetricKey(size: .bits256)
        let file = PersonalVault.Attachment(name: picked.name, image: picked.kind == "image", size: picked.data.count)
        let note = try next.document.attach(file, caption: caption, key: key.withUnsafeBytes { Data($0) })
        let path = try location(owner, session.header.id).appendingPathExtension(note.id.uuidString)
        guard let sealed = try AES.GCM.seal(picked.data, using: key, authenticating: fileContext(session, note.id)).combined
        else { throw Failure.unavailable }
        try session.scope.check()
        try sealed.write(to: path, options: [.withoutOverwriting, .completeFileProtection])
        do {
            _ = try write(next)
        } catch {
            try? FileManager.default.removeItem(at: path)
            throw error
        }
        return next
    }

    func readFile(_ session: Session, note: PersonalVault.Note) throws -> Data {
        _ = try checked(session)
        guard let file = note.attachment, file.valid else { throw Failure.stale }
        let key = try SymmetricKey(data: session.document.key(for: note))
        let path = try location(session.scope.owner, session.header.id).appendingPathExtension(note.id.uuidString)
        let info = try path.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink == false, info.fileSize == file.size + 28
        else { throw Failure.unavailable }
        let box = try AES.GCM.SealedBox(combined: Data(contentsOf: path))
        let data = try AES.GCM.open(box, using: key, authenticating: fileContext(session, note.id))
        try session.scope.check()
        guard data.count == file.size else { throw Failure.unavailable }
        return data
    }

    func rename(_ session: Session, title: String, tint: PersonalVault.Tint?) throws -> Session {
        var entries = try load(session.scope.owner)
        guard let i = entries.firstIndex(where: { $0.header == session.header }) else { throw Failure.stale }
        try entries[i].header.rename(title, tint: tint)
        try store(entries, scope: session.scope)
        var next = session
        next.header = entries[i].header
        return next
    }

    @discardableResult
    func changeLock(_ proof: PersonalVault.LockAuthorization, previous: [Header],
                    change: PersonalVault.LockChange, authority: XauProfile.VaultAuthority? = nil,
                    pin: String? = nil) throws -> Header {
        let scope = proof.scope
        try scope.check()
        var entries = try load(scope.owner)
        guard entries.map(\.header) == previous,
              let i = entries.firstIndex(where: { $0.header == proof.header }) else { throw Failure.stale }
        let next = try proof.header.changing(change, among: previous)
        switch change {
        case .individual:
            guard authority == nil, pin == nil else { throw Failure.stale }
        case .use, .renewPIN:
            guard let authority, (next.method == .separate) == (pin != nil) else { throw Failure.stale }
            if change == .renewPIN, let pin {
                let old = entries[i].envelope
                let test = try XauProfile.conversationKey(pin, salt: old.salt)
                let box = try AES.GCM.SealedBox(combined: old.sealed)
                if (try? AES.GCM.open(box, using: test, authenticating: context(scope.owner, next.id))) != nil {
                    throw Failure.samePIN
                }
            }
            entries[i].envelope = try envelope(key: proof.key, scope: scope, id: next.id,
                                               authority: authority, pin: pin)
        }
        entries[i].header = next
        try store(entries, scope: scope)
        return next
    }

}
