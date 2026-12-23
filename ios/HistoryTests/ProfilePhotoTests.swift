import CryptoKit
import ImageIO
import UIKit
import XCTest
@testable import XauXatNext

final class ProfilePhotoTests: XCTestCase {
    @MainActor
    private func image() -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: 720, height: 720)
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            for n in 0..<360 {
                UIColor(hue: CGFloat(n % 13) / 13, saturation: 0.9, brightness: 0.8, alpha: 1).setFill()
                context.fill(CGRect(x: n * 2, y: 0, width: 2, height: 720))
            }
        }
    }

    @MainActor
    func testLocalJPEGFitsBothConfirmationsAndTheContactRenderer() throws {
        let crop = try XCTUnwrap(XauAvatarPicker.prepared(image()))
        let photo = try XCTUnwrap(ProfilePhoto.encode(crop))
        XCTAssertTrue(photo.dataURL.hasPrefix("data:image/jpg;base64,"))
        XCTAssertLessThanOrEqual(photo.dataURL.utf8.count, 10_400)
        let thumb = try XCTUnwrap(ContactPhoto.decode(photo.dataURL))
        XCTAssertEqual(thumb.width, thumb.height)
        XCTAssertLessThanOrEqual(thumb.width, 300)
        let bytes = try XCTUnwrap(Data(base64Encoded: String(photo.dataURL.dropFirst("data:image/jpg;base64,".count))))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(bytes as CFData, nil))
        let metadata = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertNil(metadata[kCGImagePropertyGPSDictionary])
        XCTAssertNil(ProfilePhoto(dataURL: "https://example.invalid/a.jpg"))
        XCTAssertNil(ProfilePhoto(dataURL: "data:image/jpg;base64,/9j/"))
        XCTAssertNil(ProfilePhoto(dataURL: photo.dataURL + String(repeating: "A", count: 10_400)))
    }

    @MainActor
    func testLibraryUsesLocalBoundedImagesAndRejectsUnreadableSelections() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data([0, 1, 2]).write(to: url)
        XCTAssertNil(XauAvatarPicker.thumbnail(url))
        try XCTUnwrap(image().pngData()).write(to: url)
        let thumb = try XCTUnwrap(XauAvatarPicker.thumbnail(url))
        XCTAssertLessThanOrEqual(max(thumb.width, thumb.height), 1536)
        XCTAssertNil(XauAvatarPicker.thumbnail(try XCTUnwrap(URL(string: "https://example.invalid/test"))))
    }

    @MainActor
    func testProfileStorageIsIsolatedEncryptedAndRemovalSurvivesUnlock() throws {
        let account = UUID(), other = UUID()
        let key = SymmetricKey(size: .bits256)
        let salt = Data(repeating: 7, count: 16)
        let file = ProfilePhotoFile(account: account, key: key, salt: salt)
        let second = ProfilePhotoFile(account: other, key: key, salt: salt)
        let path = try file.location()
        let secondPath = try second.location()
        defer {
            try? FileManager.default.removeItem(at: path)
            try? FileManager.default.removeItem(at: secondPath)
        }
        XCTAssertNil(try file.read(name: "Ana").photo)
        let photo = try XCTUnwrap(ProfilePhoto.encode(image()))
        try file.write(photo)
        let protected = try Data(contentsOf: path)
        XCTAssertNil(protected.range(of: Data(photo.dataURL.utf8)))
        let root = path.deletingLastPathComponent()
        XCTAssertTrue(try root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        #if !targetEnvironment(simulator)
        let attrs = try FileManager.default.attributesOfItem(atPath: path.path)
        XCTAssertEqual(attrs[.protectionKey] as? FileProtectionType, .complete)
        #endif
        let reopened = ProfilePhotoFile(account: account, key: key, salt: salt)
        XCTAssertTrue(try reopened.read(name: "Ana").photo == photo)
        XCTAssertNil(try second.read(name: "Ana").photo)
        try protected.write(to: secondPath)
        XCTAssertThrowsError(try second.read(name: "Ana"))
        let wrong = ProfilePhotoFile(account: account, key: SymmetricKey(size: .bits256), salt: salt)
        XCTAssertThrowsError(try wrong.read(name: "Ana"))
        // A broken profile must not broadcast an accidental removal. Only
        // explicit confirmation may overwrite an unreadable saved photo.
        try Data(repeating: 0, count: 80).write(to: path)
        XCTAssertThrowsError(try file.read(name: "Ana"))
        let unreadable = try? file.read(name: "Ana")
        XCTAssertNil(unreadable)
        XCTAssertFalse(ProfilePublication.canSave(nil, current: unreadable))
        XCTAssertTrue(ProfilePublication.canSave(photo, current: unreadable))
        XCTAssertFalse(ProfilePublication.canSave(photo, current: unreadable, removeUnreadable: true))
        XCTAssertTrue(ProfilePublication.canSave(nil, current: unreadable, removeUnreadable: true))
        try reopened.write(nil)
        let recovered = try file.read(name: "Ana")
        XCTAssertNil(recovered.photo)
        XCTAssertEqual(recovered.command(for: account), ["op": "profile", "name": "Ana"])
        XCTAssertFalse(ProfilePublication.canSave(nil, current: recovered, removeUnreadable: true))
        XCTAssertFalse(ProfilePublication.canSave(nil, current: recovered))
    }

    @MainActor
    func testAliasAndDifferentOrLockedAccountsNeverGetThePrimaryPhoto() throws {
        let id = UUID()
        let photo = try XCTUnwrap(ProfilePhoto.encode(image()))
        let profile = ProfilePublication(account: id, name: "Ana", photo: photo)
        let pairing = ProfilePublication.pairing(name: "Ana", account: id, profile: profile)
        XCTAssertTrue(pairing["image"] == photo.dataURL)
        XCTAssertEqual(ProfilePublication.disclosure(for: pairing, accepting: false),
                       "O contacto vai ver o teu nome, Ana, e a tua fotografia de perfil.")
        XCTAssertEqual(ProfilePublication.disclosure(for: pairing, accepting: true),
                       "Ao aceitar, partilhas o teu nome, Ana, e a tua fotografia de perfil.")
        for fields in [
            ProfilePublication.pairing(name: "Outro", account: id, profile: profile),
            ProfilePublication.pairing(name: "Ana", account: UUID(), profile: profile),
            ProfilePublication.pairing(name: "Ana", account: id, profile: nil)
        ] {
            XCTAssertNil(fields["image"])
            XCTAssertEqual(fields["sharing"], "private")
            for accepting in [true, false] {
                let notice = ProfilePublication.disclosure(for: fields, accepting: accepting)
                XCTAssertFalse(notice.contains("fotografia"))
                XCTAssertTrue(notice.contains(try XCTUnwrap(fields["name"])))
            }
        }
        XCTAssertNil(profile.command(for: UUID()))
        XCTAssertTrue(profile.command(for: id)?["image"] == photo.dataURL)
        let removed = ProfilePublication(account: id, name: "Ana", photo: nil)
        XCTAssertEqual(removed.command(for: id), ["op": "profile", "name": "Ana"])
        let withoutImage = ProfilePublication.pairing(name: "Ana", account: id, profile: removed)
        XCTAssertEqual(ProfilePublication.disclosure(for: withoutImage, accepting: false),
                       "O contacto vai ver o teu nome, Ana.")
        XCTAssertEqual(ProfilePublication.disclosure(for: withoutImage, accepting: true),
                       "Ao aceitar, partilhas o teu nome, Ana.")
    }
}
