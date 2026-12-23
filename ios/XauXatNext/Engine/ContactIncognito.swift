import Foundation
import Security

/// One pseudonym per invitation. Never derive it from a contact, from
/// another slot or from the name of the user's account.
struct ContactIncognito: Equatable, Sendable {
    let name: String

    static func generate(excluding current: String, previous: String? = nil) -> Self {
        let animals = ["Lince", "Panda", "Pinguim", "Falcão", "Lobo", "Tucano", "Mocho", "Coala",
                       "Golfinho", "Gato", "Texugo", "Pavão", "Corvo", "Melro", "Tigre", "Castor"]
        let colours = ["Azul", "Amarelo", "Vermelho", "Verde", "Violeta", "Dourado", "Roxo", "Cinza",
                       "Escarlate", "Prateado", "Coral", "Laranja", "Branco", "Turquesa", "Lilás", "Cobre"]
        while true {
            let name = "\(animals.randomElement()!) \(colours.randomElement()!) \(Int.random(in: 1000...9999))"
            if name.localizedCaseInsensitiveCompare(current) != .orderedSame && name != previous {
                return Self(name: name)
            }
        }
    }

    var fields: [String: String] { ["name": name, "sharing": "private"] }

    static func disclosure(name: String) -> String {
        "Este contacto vai ver apenas o nome \(name). A fotografia e as alterações ao teu perfil não serão partilhadas."
    }
}

/// The user may close the QR sheet or the app between showing an invitation
/// and accepting a request. Absence and a failed read must stay distinct.
struct ContactIncognitoStore: Sendable {
    private let account: String
    init(_ identity: DirectIdentity) {
        account = HistoryScope(environment: identity.environment, profile: identity.profile,
                               conversation: identity.conversation, paired: true).account
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "pt.exsoria.xauxat.next.incognito.v1",
         kSecAttrAccount as String: account, kSecAttrSynchronizable as String: false]
    }

    func load() throws -> ContactIncognito? {
        var q = query
        q[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = result as? Data,
              let name = String(data: bytes, encoding: .utf8), ProfileName.valid(name) else {
            throw PairedFailure.unavailable
        }
        return ContactIncognito(name: name)
    }

    func write(_ value: ContactIncognito?) throws {
        if let value {
            guard ProfileName.valid(value.name) else { throw PairedFailure.invalid }
            let attributes: [String: Any] = [kSecValueData as String: Data(value.name.utf8)]
            var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
            if status == errSecItemNotFound {
                var entry = query.merging(attributes) { _, rhs in rhs }
                entry[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
                status = SecItemAdd(entry as CFDictionary, nil)
            }
            guard status == errSecSuccess else { throw PairedFailure.unavailable }
        } else {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw PairedFailure.unavailable }
        }
    }
}
