import Foundation
import Security

/// Called only after committing a confirmed, successful duress challenge.
/// Keep indexes until their children are retired. Missing items are valid
/// on resumption. Never clear a shared directory or an entire service.
enum XauRetiredProfile {
    private typealias Keys = XauBackupKeychain
    private typealias Service = XauBackupPackage.Service

    static func remove(_ plan: ProfileAccounts.Retirement) throws {
        guard plan.valid else { throw XauDuressCredential.Failure.unavailable }
        let disk = try XauBackupDisk()
        for owner in plan.owners {
            let name = owner.uuidString
            let slots = (0..<XauContactSlots.count).map { XauContactSlots.slot(profile: owner, position: $0).account }
            for slot in slots + ["groups-" + name] {
                guard let index = try Keys.read(.index, slot) else { continue }
                let decoder = JSONDecoder()
                let all: [DirectIdentity]
                if let identity = try? decoder.decode(DirectIdentity.self, from: index.data) {
                    all = [identity]
                } else {
                    all = try decoder.decode([DirectIdentity].self, from: index.data)
                }
                guard !all.isEmpty else { throw XauDuressCredential.Failure.unavailable }
                for identity in all {
                    let scope = HistoryScope(environment: identity.environment, profile: identity.profile,
                                             conversation: identity.conversation, paired: true)
                    let local = ConversationLock.Scope(owner: owner, identity: identity).account
                    try forget(.paired, scope.account)
                    try forget(.marker, scope.account)
                    try forget(.incognito, scope.account)
                    try forget(.mute, local)
                    try forget(.lock, local)
                    try disk.retireHistory(scope)
                }
                try forget(.index, slot)
            }

            // Only tagged records can be attributed safely for opaque group
            // and content identifiers. Untagged legacy counters contain no
            // message body or history key and are not guessed.
            let tag = Keys.tag(owner)
            for service in [Service.lock, .attempts] {
                for (id, marker) in try Keys.metadata(service) where marker == tag {
                    try forget(service, id, owner: tag)
                }
            }
            if let archive = try Keys.read(.archive, name) {
                let info = try JSONDecoder().decode(GroupArchive.self, from: archive.data)
                try forget(.lock, ConversationLock.Scope(owner: owner, archivePIN: info.pin).account)
                try forget(.archive, name)
            }
            let vaults = try XauBackupInventory.retiredVaults(owner)
            try disk.retirePersonalFiles(owner: owner, vaults: vaults)
            try forget(.vault, name)
            try erase("call-relays.v1", name.lowercased(), owner: nil)
        }
    }

    private static func forget(_ service: Service, _ account: String, owner: Data? = nil) throws {
        try erase(service.rawValue, account, owner: owner)
    }

    private static func erase(_ service: String, _ account: String, owner: Data?) throws {
        guard !account.isEmpty else { throw XauDuressCredential.Failure.unavailable }
        var item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "pt.exsoria.xauxat.next." + service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false
        ]
        if let owner { item[kSecAttrGeneric as String] = owner }
        let status = SecItemDelete(item as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw XauDuressCredential.Failure.unavailable
        }
    }
}
