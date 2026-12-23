import CryptoKit
import Security
import SwiftUI
import XCTest
@testable import XauXatNext

private struct ProfileNameSample: View {
    @State var name: String
    @FocusState private var focus: Bool

    var body: some View {
        XauProfileNameField(name: $name, focus: $focus, invalid: !ProfileName.valid(name),
                            palette: XauXatPalette(.dark))
    }
}

final class ProfileEditingTests: XCTestCase {
    @MainActor
    func testNameFieldFitsCompactScreensWithLongNamesAndValidation() async {
        if #available(iOS 16, *) {
            let size = CGSize(width: 276, height: 900)
            for name in ["", "Ana", String(repeating: "🦊", count: 51)] {
                for category in [ContentSizeCategory.large, .accessibilityLarge] {
                    let sample = ProfileNameSample(name: name).environment(\.sizeCategory, category)
                    let fit = UIHostingController(rootView: sample).sizeThatFits(in: size)
                    XCTAssertGreaterThanOrEqual(fit.height, 59)
                    XCTAssertLessThanOrEqual(fit.width, size.width + 1)
                }
            }
        }
    }

    #if DEBUG
    @MainActor
    func testNameAndApprovedRecipientsSurviveOnlyTheCorrectPINAndAccount() async throws {
        let id = UUID(), peer = DirectIdentity(environment: UUID(), profile: UUID(), conversation: UUID())
        let pin = String(Int.random(in: 100_000...899_999))
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "pt.exsoria.xauxat.next.profile.v1",
            kSecAttrAccount as String: "test-\(id.uuidString)", kSecAttrSynchronizable as String: false
        ]
        defer { SecItemDelete(item as CFDictionary) }
        let profile = XauProfile(testProfile: id)
        await profile.load()
        await profile.submit(displayName: "Ana", pin: pin, access: nil, agreed: true)
        let account = try XCTUnwrap(profile.slotID)
        let file = ProfilePhotoFile(account: account, key: SymmetricKey(size: .bits256), salt: Data(count: 16))
        let url = try file.location()
        defer { try? FileManager.default.removeItem(at: url) }
        let old = try XCTUnwrap(profile.prepareProfile(name: "Eva", photo: nil, recipients: [peer]))
        let changed = await profile.saveProfile(old, recipients: [])
        XCTAssertFalse(changed)
        XCTAssertEqual(profile.name, "Ana")
        profile.lock()
        XCTAssertNil(profile.name)
        XCTAssertNil(profile.publication)
        await profile.submit(displayName: "", pin: pin, access: nil, agreed: false)
        let stale = await profile.saveProfile(old, recipients: [peer])
        XCTAssertFalse(stale)
        let fresh = try XCTUnwrap(profile.prepareProfile(name: "Eva", photo: nil, recipients: [peer]))
        let saved = await profile.saveProfile(fresh, recipients: [peer])
        XCTAssertTrue(saved)
        XCTAssertEqual(profile.name, "Eva")
        profile.lock()
        let reopened = XauProfile(testProfile: id)
        await reopened.load()
        await reopened.submit(displayName: "", pin: "900001", access: nil, agreed: false)
        XCTAssertNil(reopened.name)
        XCTAssertNil(reopened.publication)
        await reopened.submit(displayName: "", pin: pin, access: nil, agreed: false)
        XCTAssertEqual(reopened.slotID, account)
        XCTAssertEqual(reopened.name, "Eva")
        XCTAssertEqual(reopened.publication?.name, "Eva")
        XCTAssertEqual(reopened.publication?.destinations, [peer])
        XCTAssertEqual(reopened.publication?.revision, fresh.id)
        reopened.lock()
    }
    #endif
}
