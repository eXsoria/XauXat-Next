import Foundation
#if canImport(Security)
import Security
#endif

/// The legacy text format puts user info before the host. Split it before
/// constructing an ICE server. Credentials never become a signaling URL.
enum XauCallServerList {
    static func parse(_ lines: [String]) throws -> [XauCallRelay] {
        guard lines.count <= 8, lines.allSatisfy({ $0.utf8.count <= 12_288 }) else {
            throw XauCallError.configuration
        }
        let addresses = lines.flatMap { $0.split(whereSeparator: \.isWhitespace) }
        guard (1...8).contains(addresses.count) else { throw XauCallError.configuration }
        let servers = try addresses.map { address -> XauCallRelay in
            let parts = address.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, parts[0] == "turn" || parts[0] == "turns" else {
                throw XauCallError.configuration
            }
            let body = parts[1].hasPrefix("//") ? parts[1].dropFirst(2) : parts[1]
            let source = body.split(separator: "@", omittingEmptySubsequences: false)
            guard source.count == 2 else { throw XauCallError.configuration }
            let auth = source[0].split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard auth.count == 2, let user = auth[0].removingPercentEncoding,
                  let secret = auth[1].removingPercentEncoding else { throw XauCallError.configuration }
            return XauCallRelay(urls: ["\(parts[0]):\(source[1])"], username: user, credential: secret)
        }
        return try validate(servers)
    }

    static func validate(_ servers: [XauCallRelay]) throws -> [XauCallRelay] {
        let addresses = servers.flatMap(\.urls).map { $0.lowercased() }
        guard XauCallRelay.validated(servers), Set(addresses).count == addresses.count,
              !addresses.contains(where: { $0.contains(".onion:") }) else {
            throw XauCallError.configuration
        }
        return servers
    }
}

#if canImport(Security)
actor XauCallOptions {
    static let shared = XauCallOptions()

    enum Summary: Equatable, Sendable {
        case preset(Int)
        case custom([String])
        case unreadable
    }

    static func relays(for owner: UUID) async throws -> [XauCallRelay] {
        let servers = try await shared.load(for: owner)
        try Task.checkCancellation()
        return servers
    }

    private func load(for owner: UUID) throws -> [XauCallRelay] {
        if let custom = try overrideList(for: owner) { return custom }
        guard Bundle.main.object(forInfoDictionaryKey: "XauXatCallRelaysBase64") != nil else { return [] }
        return try XauCallServerList.validate(XauCallRelay.bundled)
    }

    /// Settings receive only the validated endpoint names. Even on Edit we
    /// never read an existing password into a text field or the pasteboard.
    func summary(for owner: UUID) throws -> Summary {
        do {
            if let custom = try overrideList(for: owner) { return .custom(custom.flatMap(\.urls)) }
            return .preset(XauCallRelay.bundled.flatMap(\.urls).count)
        } catch XauCallError.configuration { return .unreadable }
    }

    private func query(_ owner: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "pt.exsoria.xauxat.next.call-relays.v1",
         kSecAttrAccount as String: owner.uuidString.lowercased(),
         kSecAttrSynchronizable as String: false]
    }

    private func overrideList(for owner: UUID) throws -> [XauCallRelay]? {
        try Task.checkCancellation()
        var attributes = query(owner)
        attributes[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw XauCallError.unavailable }
        guard let data = result as? Data, data.count <= 16_384,
              let saved = try? JSONDecoder().decode([XauCallRelay].self, from: data) else {
            throw XauCallError.configuration
        }
        return try XauCallServerList.validate(saved)
    }

    func replace(_ lines: [String], for owner: UUID) throws -> Summary {
        try Task.checkCancellation()
        let servers = try XauCallServerList.parse(lines)
        let data = try JSONEncoder().encode(servers)
        guard data.count <= 16_384 else { throw XauCallError.configuration }
        let key = query(owner)
        let values: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        try Task.checkCancellation()
        var status = SecItemUpdate(key as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(key.merging(values) { _, value in value } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw XauCallError.unavailable }
        return .custom(servers.flatMap(\.urls))
    }

    func reset(for owner: UUID) throws -> Summary {
        try Task.checkCancellation()
        let status = SecItemDelete(query(owner) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw XauCallError.unavailable }
        return .preset(XauCallRelay.bundled.flatMap(\.urls).count)
    }
}
#endif
