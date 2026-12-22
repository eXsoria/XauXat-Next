// Test only synthetic payloads. Do not pass real invitations to a CI job.
import Foundation

private let signed = "https://smp8.simplex.im/i?xauxat_test=" + String(repeating: "A9-_", count: 215)
private let full = "simplex:/invitation#/?v=8&smp=smp%3A%2F%2Ffixture&e2e=" + String(repeating: "pQa", count: 815)
private func check(_ candidates: [String], _ expected: XauInviteQR.Failure) {
    do {
        _ = try XauInviteQR.single(candidates)
        fatalError("Expected invalid input")
    } catch { precondition(error as? XauInviteQR.Failure == expected) }
}

let one = try XauInviteQR.single([signed, signed])
let pasted = try XauInviteQR.single(["\n \(full)\r\n"])
precondition(one == signed && pasted == full)
check([signed, full], .multipleCodes)
check(["", ""], .noCode)
check(["mailto:example"], .invalid)
check(["https://example.test/a\nb"], .invalid)
check(["simplex:/" + String(repeating: "a", count: 16_385)], .invalid)
print("QR single-input, duplicate, size, whitespace and control-character checks passed")

#if canImport(CoreImage)
import CoreImage
import ImageIO

func roundTrip(_ payload: String) throws {
    guard let image = XauInviteQR.render(payload) else { fatalError("Could not encode QR symbol") }
    precondition(image.width == image.height && image.width <= 1280)
    let decoded = try XauInviteQR.read(image)
    precondition(decoded == payload)
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
    defer { try? FileManager.default.removeItem(at: tmp) }
    guard let sink = CGImageDestinationCreateWithURL(tmp as CFURL, "public.png" as CFString, 1, nil) else {
        fatalError("Could not create synthetic QR image")
    }
    CGImageDestinationAddImage(sink, image, nil)
    precondition(CGImageDestinationFinalize(sink))
    let selected = try XauInviteQR.readImage(at: tmp)
    precondition(selected == payload)
}
try roundTrip(signed)
try roundTrip(full)
precondition(XauInviteQR.render(String(repeating: "z", count: 2_953)) != nil)
precondition(XauInviteQR.render(String(repeating: "z", count: 2_954)) == nil)
precondition(XauInviteQR.render("") == nil)
print("QR image round trips and byte-capacity checks passed")
#endif
