//
//  KeyChain.swift
//  SimpleXChat
//
//  Created by Evgeny on 04/09/2022.
//  Copyright © 2022 SimpleX Chat. All rights reserved.
//

// AGPL-3.0-only. 2026-12-22: extracted only the sender for offline tests from
// https://github.com/eXsoria/XauXat/blob/141caa446145ad76b45135fc78409b5c1901362a/apps/ios/SimpleXChat/KeyChain.swift
import Foundation
import CryptoKit

private let CONTACT_INVITE_ENVELOPE_QUERY_ITEM: String = "xau_invite"

public struct XauXatContactInvitePermissions: Codable, Hashable, Sendable {
    public var messages: Bool
    public var calls: Bool

    public init(messages: Bool = true, calls: Bool = true) {
        self.messages = messages
        self.calls = calls
    }

    public var isRestricted: Bool { !messages || !calls }
}

private struct XauXatContactInviteEnvelope: Codable {
    var version: Int
    var link: String
    var expiresAt: Int64?
    var publicKey: String
    var signature: String
    var messages: Bool?
    var calls: Bool?
    var links: [String]?
}

private func xauXatBase64URL(_ data: Data) -> String {
    data.base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}

private func xauXatContactInviteCanonicalData(
    links: [String],
    expiresAt: Int64?,
    permissions: XauXatContactInvitePermissions,
    version: Int
) -> Data {
    let firstLink = links.first ?? ""
    if version == 1, let expiresAt {
        return Data("xauxat-contact-invite-v1\n\(expiresAt)\n\(firstLink)".utf8)
    }
    let prefix = "xauxat-contact-invite-v\(version)\n\(expiresAt.map { String($0) } ?? "never")\n\(permissions.messages ? 1 : 0)\n\(permissions.calls ? 1 : 0)\n"
    return Data((prefix + links.joined(separator: "\n")).utf8)
}

public func xauXatSignedContactInviteLink(
    links: [String],
    expiresAt: Date?,
    permissions: XauXatContactInvitePermissions = .init()
) -> String? {
    guard let firstLink = links.first, !links.contains(where: { $0.isEmpty }),
          var components = URLComponents(string: firstLink) else { return nil }
    // A fresh signing key per rendered invite avoids introducing a reusable,
    // globally correlatable identifier across otherwise anonymous links.
    let key = P256.Signing.PrivateKey()
    let expiry = expiresAt.map { Int64($0.timeIntervalSince1970) }
    guard let signature = try? key.signature(for: xauXatContactInviteCanonicalData(
        links: links,
        expiresAt: expiry,
        permissions: permissions,
        version: 3
    )) else { return nil }
    let envelope = XauXatContactInviteEnvelope(
        version: 3,
        link: firstLink,
        expiresAt: expiry,
        publicKey: xauXatBase64URL(key.publicKey.x963Representation),
        signature: xauXatBase64URL(signature.rawRepresentation),
        messages: permissions.messages,
        calls: permissions.calls,
        links: links
    )
    guard let envelopeData = try? JSONEncoder().encode(envelope) else { return nil }
    components.fragment = nil
    components.queryItems = [URLQueryItem(name: CONTACT_INVITE_ENVELOPE_QUERY_ITEM, value: xauXatBase64URL(envelopeData))]
    return components.string
}
