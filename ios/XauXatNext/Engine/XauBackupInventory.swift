import CryptoKit
import Foundation

/// Derive every storage address from the identities authorised by the PIN.
/// No bundle identifiers, arbitrary Keychain queries or external paths come
/// from the archive. A retired invitation is never reactivated on restore.
struct XauBackupInventory {
    typealias Package = XauBackupPackage
    typealias Keys = XauBackupKeychain
    private let owners: Set<String>
    private let tags: Set<Data>
    private var slots = [String: UUID]()
    private var locks = Set<String>()
    private var direct = Set<String>()
    private var histories = Set<String>()
    private var vaults = Set<String>()

    private struct Vault: Decodable {
        let header: PersonalVault.Header
        let envelope: ProfilePINRecord
    }

    private init(_ ids: [UUID]) {
        owners = Set(ids.map(\.uuidString))
        tags = Set(ids.map(Keys.tag))
        for owner in ids {
            slots["groups-" + owner.uuidString] = owner
            for i in 0..<XauContactSlots.count {
                slots[XauContactSlots.slot(profile: owner, position: i).account] = owner
            }
        }
    }

    private mutating func index(_ record: Package.Credential) throws -> Package.Credential {
        guard let owner = slots[record.account] else { throw XauBackupIssue.invalid }
        let decoder = JSONDecoder()
        let current: DirectIdentity
        if let one = try? decoder.decode(DirectIdentity.self, from: record.data) { current = one }
        else if let one = try decoder.decode([DirectIdentity].self, from: record.data).first { current = one }
        else { throw XauBackupIssue.incomplete }
        let scope = HistoryScope(environment: current.environment, profile: current.profile,
                                 conversation: current.conversation, paired: true)
        guard histories.insert(scope.account).inserted else { throw XauBackupIssue.invalid }
        let lock = ConversationLock.Scope(owner: owner, identity: current).account
        direct.insert(lock)
        locks.insert(lock)
        return .init(service: .index, account: record.account, data: try JSONEncoder().encode(current))
    }

    private mutating func register(_ record: Package.Credential) throws {
        guard owners.contains(record.account), let owner = UUID(uuidString: record.account) else {
            throw XauBackupIssue.invalid
        }
        let decoder = JSONDecoder()
        switch record.service {
        case .archive:
            let value = try decoder.decode(GroupArchive.self, from: record.data)
            guard value.valid else { throw XauBackupIssue.incomplete }
            locks.formUnion(value.entries)
            locks.insert(ConversationLock.Scope(owner: owner, archivePIN: value.pin).account)
        case .vault:
            let entries = try decoder.decode([Vault].self, from: record.data)
            guard !entries.isEmpty else { throw XauBackupIssue.incomplete }
            for entry in entries {
                guard entry.header.valid, entry.envelope.valid, entry.envelope.sealed.count == 60,
                      entry.envelope.biometric == nil else { throw XauBackupIssue.incomplete }
                let context = Data("pt.exsoria.xauxat.next.personal-vault.v1/\(owner)/\(entry.header.id)".utf8)
                let name = SHA256.hash(data: context).map { String(format: "%02x", $0) }.joined()
                guard vaults.insert(name).inserted else { throw XauBackupIssue.invalid }
            }
        default: throw XauBackupIssue.invalid
        }
    }

    static func retiredVaults(_ owner: UUID) throws -> Set<String> {
        var index = Self([owner])
        if let record = try Keys.read(.vault, owner.uuidString) { try index.register(record) }
        return index.vaults
    }

    static func capture(owners: [UUID], paired: Bool, profile: Data, disk: XauBackupDisk) throws -> Package {
        var scope = Self(owners)
        var credentials = [Package.Credential]()
        for (name, _) in try Keys.metadata(.index) where scope.slots[name] != nil {
            guard let record = try Keys.read(.index, name) else { throw XauBackupIssue.incomplete }
            credentials.append(try scope.index(record))
        }
        for owner in scope.owners.sorted() {
            for service in [Package.Service.archive, .vault] {
                if let record = try Keys.read(service, owner) {
                    try scope.register(record)
                    credentials.append(record)
                }
            }
        }
        for address in scope.histories.sorted() {
            try Task.checkCancellation()
            for service in [Package.Service.paired, .incognito, .marker] {
                if let entry = try Keys.read(service, address) { credentials.append(entry) }
            }
        }
        for address in scope.direct.sorted() {
            if let entry = try Keys.read(.mute, address) { credentials.append(entry) }
        }
        for service in [Package.Service.lock, .attempts] {
            for (name, tag) in try Keys.metadata(service) {
                if let tag {
                    if !scope.tags.contains(tag) {
                        guard service != .lock || !scope.locks.contains(name) else { throw XauBackupIssue.invalid }
                        continue
                    }
                } else if paired && !(service == .lock && scope.locks.contains(name)) {
                    // Unknown legacy group/counter ownership cannot be
                    // guessed or silently excluded in a paired installation.
                    throw XauBackupIssue.unsupported
                }
                guard let record = try Keys.read(service, name), record.marker == tag else {
                    throw XauBackupIssue.incomplete
                }
                credentials.append(record)
            }
        }
        try disk.capture(.photo, names: scope.owners)
        try disk.capture(.theme, names: scope.owners)
        try disk.capture(.expressions, names: scope.owners)
        try disk.capture(.vault, names: scope.vaults)
        try disk.capture(.paired, names: scope.histories)
        let result = Package(id: UUID(), owners: owners, profile: profile, credentials: credentials, files: disk.files)
        try validate(result)
        return result
    }

    static func validate(_ package: Package) throws {
        // Enforce both directions of the credential/current check on source
        // and destination before accepting even one owner or file path.
        try package.validate()
        var scope = Self(package.owners)
        var keys = Set<String>()
        for item in package.credentials where item.service == .index {
            guard (try? JSONDecoder().decode(DirectIdentity.self, from: item.data)) != nil else {
                throw XauBackupIssue.invalid
            }
            _ = try scope.index(item)
        }
        for item in package.credentials {
            switch item.service {
            case .index: break
            case .archive, .vault: try scope.register(item)
            case .paired, .incognito, .marker:
                guard scope.histories.contains(item.account) else { throw XauBackupIssue.invalid }
                if item.service == .paired { keys.insert(item.account) }
            case .mute:
                guard scope.direct.contains(item.account), item.data == Data([1]) else { throw XauBackupIssue.invalid }
            case .lock, .attempts:
                guard Data(base64Encoded: item.account)?.count == 32,
                      item.marker.map(scope.tags.contains) ?? true else { throw XauBackupIssue.invalid }
            }
        }
        var manifests = Set<String>()
        for item in package.files {
            let path = item.path.components(separatedBy: "/")
            let name = path[0]
            switch item.area {
            case .photo, .theme:
                guard path.count == 1, scope.owners.contains(name) else { throw XauBackupIssue.invalid }
                if item.area == .theme, !(28...ConversationTheme.recordLimit + 28).contains(item.data.count) {
                    throw XauBackupIssue.invalid
                }
            case .expressions:
                guard path.count == 2, scope.owners.contains(name), path[1].hasSuffix(".sealed"),
                      path[1] == "pack.sealed" || UUID(uuidString: String(path[1].dropLast(7))) != nil
                else { throw XauBackupIssue.invalid }
            case .vault:
                let parts = name.components(separatedBy: ".")
                guard path.count == 1, scope.vaults.contains(parts[0]), parts.count == 1 ||
                        (parts.count == 2 && UUID(uuidString: parts[1]) != nil) else { throw XauBackupIssue.invalid }
                if parts.count == 1 { manifests.insert(name) }
            case .paired:
                guard keys.contains(name), (2...3).contains(path.count), let file = path.last else {
                    throw XauBackupIssue.incomplete
                }
                if path.count == 3 {
                    let folder = path[1]
                    let room = (folder.hasPrefix("owned-") || folder.hasPrefix("group-")) &&
                        folder.count == 38 && folder.dropFirst(6).allSatisfy(\.isHexDigit)
                    guard folder == "contact-address" || room else { throw XauBackupIssue.unsupported }
                }
                guard file == "current" || file == "composer-v1" || file.hasPrefix("theme-v1-") ||
                        (file.hasPrefix("xftp-") && file.hasSuffix(".v1")) else { throw XauBackupIssue.unsupported }
            }
        }
        guard manifests == scope.vaults else { throw XauBackupIssue.incomplete }
    }
}
