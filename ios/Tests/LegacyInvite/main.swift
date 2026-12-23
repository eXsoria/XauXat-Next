import Foundation

// Synthetic .invalid links. Neither sender nor reader may perform network I/O.
let short = "https://smp8.invalid/i#AAECAwQFBgcICQoLDA0ODxAREhMUFRYX/AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8"
let direct = short.replacingOccurrences(of: "https://smp8.invalid", with: "simplex:") + "?h=smp8.invalid"
let full = "https://simplex.chat/invitation#/?v=6-8&smp=smp%3A%2F%2Fchat.invalid%2Fq%23%2F%3Fv%3D4&e2e=v%3D3%26x3dh%3Dtest%252B"
let raw = full.replacingOccurrences(of: "https://simplex.chat/", with: "simplex:/")
let clock = Date(timeIntervalSince1970: 1234567890)

func signed(_ links: [String], expiry: Date? = nil, messages: Bool = true, calls: Bool = true) -> String {
    xauXatSignedContactInviteLink(links: links, expiresAt: expiry,
                                  permissions: .init(messages: messages, calls: calls))!
}

func expect(_ input: String, _ expected: XauLegacyInvite.Failure, line: UInt = #line) {
    do {
        _ = try XauLegacyInvite.unwrap(input, now: clock)
        fatalError("unexpected invitation accepted", line: line)
    } catch {
        precondition((error as? XauLegacyInvite.Failure) == expected, "wrong error", line: line)
    }
}

func modified(_ url: String, field: String, value: Any) throws -> String {
    let parts = url.components(separatedBy: "?xau_invite=")
    var encoded = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    encoded += String(repeating: "=", count: (4 - encoded.count % 4) % 4)
    var json = try JSONSerialization.jsonObject(with: Data(base64Encoded: encoded)!) as! [String: Any]
    json[field] = value
    let changed = try JSONSerialization.data(withJSONObject: json).base64EncodedString()
        .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
    return parts[0] + "?xau_invite=" + changed
}

for link in [short, direct, full] {
    let unchanged = try XauLegacyInvite.unwrap(link)
    precondition(unchanged == link)
    let rendered = signed([link])
    precondition(rendered.hasPrefix(String(link.prefix { $0 != "#" }) + "?xau_invite="))
    let parsed = try XauLegacyInvite.unwrap(rendered)
    precondition(parsed == link)
}
let next = try XauLegacyInvite.unwrap(raw)
precondition(next == raw)
#if canImport(CoreImage)
let publicShape = short.replacingOccurrences(of: "smp8.invalid", with: "smp8.simplex.im") + "?p=5223&c=1"
let code = signed([publicShape])
guard let image = XauInviteQR.render(code) else { fatalError("signed QR rendering failed") }
let recovered = try XauLegacyInvite.unwrap(XauInviteQR.read(image))
precondition(recovered == publicShape)
#endif
let invite = signed([short])
expect(try modified(invite, field: "link", value: full), .invalid)
expect(try modified(invite, field: "links", value: [full]), .invalid)
expect(try modified(invite, field: "messages", value: false), .invalid)
expect(try modified(invite, field: "signature", value: String(repeating: "A", count: 86)), .invalid)
expect(try modified(invite, field: "publicKey", value: "invalid"), .invalid)
expect(try modified(invite, field: "version", value: 4), .invalid)
expect(try modified(invite, field: "expiresAt", value: 1), .invalid)
expect(invite.replacingOccurrences(of: "smp8.invalid", with: "other.invalid"), .invalid)
expect(invite + "#fragment", .invalid)
expect(invite + "&xau_invite=x", .invalid)
expect(invite + "=", .invalid)
expect(invite + "\n", .invalid)
expect(String(repeating: "a", count: 16385), .invalid)
expect("https://xauxat.app/group-access?xau_group=example", .unsupported)
expect(signed([short], expiry: clock), .expired)
expect(signed([short], expiry: clock.addingTimeInterval(-1)), .expired)
expect(signed([short], expiry: clock.addingTimeInterval(1)), .unsupported)
// A caller that keeps the deadline can use the offer before it expires.
let timed = signed([short], expiry: clock.addingTimeInterval(1))
let decoded = try XauLegacyInvite.read(timed, now: clock)
precondition(decoded.link == short && decoded.expiresAt == 1234567891)
let atLimit = try? XauLegacyInvite.read(timed, now: clock.addingTimeInterval(1))
precondition(atLimit == nil)
let copy = try XauLegacyInvite.signedLink(raw, expiresAt: 1234567891, now: clock)
let noExpiryEnvelope = try XauLegacyInvite.signedLink(short, expiresAt: nil, now: clock)
let oneUse = try XauLegacyInvite.read(noExpiryEnvelope, now: clock)
precondition(oneUse.link == short && oneUse.expiresAt == nil)
let pasted = try XauLegacyInvite.read(copy, now: clock)
precondition(pasted.link == raw && pasted.expiresAt == 1234567891)
expect(try modified(copy, field: "expiresAt", value: 1234567999), .invalid)
expect(signed([short], expiry: clock.addingTimeInterval(1), messages: false), .unsupported)
expect(signed([short], messages: false), .unsupported)
expect(signed([short], calls: false), .unsupported)
let audioOnly = try XauLegacyInvite.read(signed([short], messages: false), now: clock)
let chatOnly = try XauLegacyInvite.read(signed([short], calls: false), now: clock)
precondition(audioOnly.access == .calls && chatOnly.access == .messages)
let restricted = try XauLegacyInvite.signedLink(direct, expiresAt: nil, access: .messages, now: clock)
let checkedRestriction = try XauLegacyInvite.read(restricted, now: clock)
precondition(checkedRestriction.access == .messages && checkedRestriction.link == direct)
expect(try modified(restricted, field: "calls", value: true), .invalid)
expect(signed([short], messages: false, calls: false), .unsupported)
expect(signed([short, direct]), .unsupported)
expect(signed(["https://smp8.invalid/c#key"]), .invalid)
expect(signed(["https://smp8.invalid/i#bad"]), .invalid)
expect(signed([invite]), .invalid)
expect("simplex:/contact#/?v=8", .unsupported)
let reusable = "simplex:/contact#/?v=1-8&smp=smp%3A%2F%2Fexample.invalid%2Fqueue%23%2F%3Fv%3D4"
let address = try XauLegacyInvite.read(reusable)
precondition(address.isAddress && address.link == reusable && address.expiresAt == nil)
expect(reusable + "&data=group", .unsupported)
expect(signed([reusable]), .invalid)
expect("https://simplex.chat.invalid/invitation#/?v=8", .invalid)
expect("simplex:/i#wrong", .invalid)
print("OK XauXat 0.0.1 signed invitations, unchanged URI bytes and fail-closed policy checks")
