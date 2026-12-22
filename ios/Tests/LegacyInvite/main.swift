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
    let rendered = signed([link])
    precondition(rendered.hasPrefix(String(link.prefix { $0 != "#" }) + "?xau_invite="))
    let parsed = try XauLegacyInvite.unwrap(rendered)
    precondition(parsed == link)
}
let next = try XauLegacyInvite.unwrap(raw)
precondition(next == raw)
#if canImport(CoreImage)
import ImageIO

// Only the disposable simulator is seeded. This signed fixture uses an
// unreachable .invalid destination and must never be submitted to a relay.
if let output = ProcessInfo.processInfo.environment["XAU_SIMULATOR_QR"] {
    let url = URL(fileURLWithPath: output)
    guard let qr = XauInviteQR.render(signed([short])),
          let sink = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
        fatalError("Cannot create synthetic invitation")
    }
    CGImageDestinationAddImage(sink, qr, nil)
    precondition(CGImageDestinationFinalize(sink))
    let selected = try XauLegacyInvite.unwrap(XauInviteQR.readImage(at: url))
    precondition(selected == short)
}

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
expect(signed([short], messages: false), .unsupported)
expect(signed([short], calls: false), .unsupported)
expect(signed([short, direct]), .unsupported)
expect(signed(["https://smp8.invalid/c#key"]), .invalid)
expect(signed(["https://smp8.invalid/i#bad"]), .invalid)
expect(signed([invite]), .invalid)
print("OK XauXat 0.0.1 signed invitations, unchanged URI bytes and fail-closed policy checks")
