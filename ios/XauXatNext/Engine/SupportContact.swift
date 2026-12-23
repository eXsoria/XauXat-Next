// The support contact comes from the signed app, as in XauXat 370.
// See ios/NOTICE.md. It is a personal SimpleX link, never an HTTP endpoint.
import Foundation
import CryptoKit
import Security

enum SupportContact {
    static let address = decode(Bundle.main.object(forInfoDictionaryKey: "XauXatSupportContactB64") as? String)

    static func decode(_ encoded: String?) -> String? {
        guard let encoded, encoded.utf8.count <= 1024, let data = Data(base64Encoded: encoded),
              data.base64EncodedString() == encoded, let value = String(data: data, encoding: .ascii),
              let hash = value.firstIndex(of: "#"), value.hasPrefix("https://smp"),
              value[..<hash].hasSuffix(".simplex.im/a"), PersonalAddress.matches(value),
              value[value.index(after: hash)...].utf8.count == 43 else { return nil }
        let digits = value[..<hash].dropFirst("https://smp".count).dropLast(".simplex.im/a".count)
        guard !digits.isEmpty, digits.allSatisfy(\.isNumber) else { return nil }
        return value
    }

    static func approved(by command: [String: String], address: String? = SupportContact.address) -> Bool {
        guard let address else { return false }
        return command["op"] == "request_contact" && command["link"] == address
    }
}

/// Only a successful outgoing request can associate a contact with support.
/// A display name, image, message or incoming invitation is never evidence.
struct SupportReceipt: Sendable {
    private let account: String

    init(_ identity: DirectIdentity) {
        account = HistoryScope(environment: identity.environment, profile: identity.profile,
                               conversation: identity.conversation, paired: true).account
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "pt.exsoria.xauxat.next.support.v1",
         kSecAttrAccount as String: account, kSecAttrSynchronizable as String: false]
    }

    private var marker: Data? {
        SupportContact.address.map { Data(SHA256.hash(data: Data($0.utf8))) }
    }

    func matches() -> Bool {
        guard let marker else { return false }
        var q = query
        q[kSecReturnData as String] = true
        var result: CFTypeRef?
        return SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess && result as? Data == marker
    }

    func remember() {
        guard let marker else { return }
        var entry = query
        entry[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        entry[kSecValueData as String] = marker
        _ = SecItemAdd(entry as CFDictionary, nil)
    }

    func remove() { _ = SecItemDelete(query as CFDictionary) }
}
