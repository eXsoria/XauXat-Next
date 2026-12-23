import CryptoKit
import ImageIO
import UIKit
import XCTest
@testable import XauXatNext

final class ProfilePhotoTests: XCTestCase {
    func testCorruptProfileDoesNotAuthorizeBlindRemovalAndPersistsAnExplicitComparison() throws {
        let account = UUID(), key = SymmetricKey(size: .bits256), salt = Data(repeating: 12, count: 16)
        let peer = DirectIdentity(environment: UUID(), profile: UUID(), conversation: UUID())
        let file = ProfilePhotoFile(account: account, key: key, salt: salt)
        let url = try file.location()
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(repeating: 1, count: 65).write(to: url)
        XCTAssertThrowsError(try file.read(name: "Ana"))
        let removal = ProfileEdit(session: UUID(), account: account, previousName: "Ana", current: nil,
                                  name: "Zoe", photo: nil, recipients: [peer],
                                  removeUnreadable: true, confirmPhotoAgain: false)
        _ = try file.save(removal, permit: ProfilePermit())
        let waiting = try file.advance(revision: removal.id, identity: peer, legacy: false) { command in
            XCTAssertEqual(command, ["op": "publish_name", "name": "Zoe", "expected": "Zoe"])
            throw PairedFailure.invalid
        }
        XCTAssertEqual(waiting, .previousName)
        let reopened = ProfilePhotoFile(account: account, key: key, salt: salt)
        let undecided = try reopened.read(name: "Ana")
        XCTAssertEqual(undecided.name, "Zoe")
        XCTAssertEqual(undecided.awaitingPreviousName, [peer])
        let old = "Eva de ensaio"
        let correction = ProfileEdit(session: UUID(), account: account, previousName: "Zoe", current: undecided,
                                     name: "Zoe", photo: nil, recipients: [peer], removeUnreadable: false,
                                     confirmPhotoAgain: false, previousSharedName: old)
        _ = try reopened.save(correction, permit: ProfilePermit())
        XCTAssertNil(try Data(contentsOf: url).range(of: Data(old.utf8)))
        var commands: [[String: String]] = []
        for _ in 0..<3 {
            _ = try file.advance(revision: correction.id, identity: peer, legacy: false) { commands.append($0) }
        }
        XCTAssertEqual(commands, [["op": "publish_name", "expected": old, "name": old],
                                  ["op": "profile", "name": old],
                                  ["op": "publish_name", "expected": old, "name": "Zoe"]])
        XCTAssertTrue(try reopened.read(name: "Ana").destinations.isEmpty)
    }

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

    @MainActor
    func testEncryptedUpgradeKeepsExactJPEGAndDropsOnlyRetiredDestinations() throws {
        let account = UUID(), key = SymmetricKey(size: .bits256), salt = Data(repeating: 3, count: 16)
        let first = DirectIdentity(environment: UUID(), profile: UUID(), conversation: UUID())
        let other = DirectIdentity(environment: UUID(), profile: UUID(), conversation: UUID())
        let file = ProfilePhotoFile(account: account, key: key, salt: salt)
        let url = try file.location()
        defer { try? FileManager.default.removeItem(at: url) }
        let photo = try XCTUnwrap(ProfilePhoto.encode(image()))
        try file.write(photo)
        let old = try file.read(name: "Ana")
        XCTAssertNil(old.revision)
        let edit = ProfileEdit(session: UUID(), account: account, previousName: "Ana", current: old,
                               name: "Eva de ensaio", photo: photo, recipients: [first, other],
                               removeUnreadable: false, confirmPhotoAgain: false)
        let revoked = ProfilePermit()
        revoked.revoke()
        XCTAssertThrowsError(try file.save(edit, permit: revoked))
        XCTAssertEqual(try file.read(name: "Ana"), old)
        let saved = try file.save(edit, permit: ProfilePermit())
        XCTAssertEqual(saved.name, edit.name)
        XCTAssertThrowsError(try file.save(edit, permit: ProfilePermit()))
        let bytes = try Data(contentsOf: url)
        for secret in [edit.name, photo.dataURL, first.conversation.uuidString, edit.id.uuidString] {
            XCTAssertNil(bytes.range(of: Data(secret.utf8)))
        }
        let resumed = ProfilePhotoFile(account: account, key: key, salt: salt)
        XCTAssertEqual(try resumed.read(name: "Ana"), saved)
        try resumed.discard([other], revision: UUID(), permit: ProfilePermit())
        XCTAssertEqual(try resumed.read(name: "Ana").destinations, [first, other])
        try resumed.discard([other], revision: edit.id, permit: ProfilePermit())
        XCTAssertEqual(try resumed.read(name: "Ana").destinations, [first])
        for (revision, recipient) in [(UUID(), first), (edit.id, other)] {
            _ = try resumed.advance(revision: revision, identity: recipient, legacy: false) { _ in
                XCTFail("Stale decision or retired recipient")
            }
        }
        var commands: [[String: String]] = []
        let result = try resumed.advance(revision: edit.id, identity: first, legacy: true) { commands.append($0) }
        XCTAssertEqual(result, .complete)
        XCTAssertEqual(commands.count, 1)
        XCTAssertEqual(commands.first?["op"], "publish_name")
        XCTAssertEqual(commands.first?["expected"], "Ana")
        XCTAssertTrue(commands.first?["image"] == photo.dataURL)
        XCTAssertTrue(try file.read(name: "Ana").destinations.isEmpty)
        _ = try file.advance(revision: edit.id, identity: first, legacy: false) { _ in XCTFail("Duplicate rename") }
    }

    @MainActor
    func testCorrectingALegacyNamePreservesTheOldJPEGUntilItsRemovalIsAuthorized() throws {
        let account = UUID(), key = SymmetricKey(size: .bits256), salt = Data(repeating: 4, count: 16)
        let peer = DirectIdentity(environment: UUID(), profile: UUID(), conversation: UUID())
        let old = "Ana\u{2028}Maria"
        let file = ProfilePhotoFile(account: account, key: key, salt: salt)
        let url = try file.location()
        defer { try? FileManager.default.removeItem(at: url) }
        let photo = try XCTUnwrap(ProfilePhoto.encode(image()))
        try file.write(photo)
        let edit = ProfileEdit(session: UUID(), account: account, previousName: old,
                               current: try file.read(name: old), name: "Ana Maria", photo: nil,
                               recipients: [peer], removeUnreadable: false, confirmPhotoAgain: false)
        _ = try file.save(edit, permit: ProfilePermit())
        let result = try file.advance(revision: edit.id, identity: peer, legacy: false) { command in
            XCTAssertEqual(command["op"], "publish_name")
            XCTAssertEqual(command["expected"], old)
            XCTAssertTrue(command["image"] == photo.dataURL)
        }
        XCTAssertEqual(result, .more)
        let resumed = ProfilePhotoFile(account: account, key: key, salt: salt)
        let removal = try resumed.advance(revision: edit.id, identity: peer, legacy: false) { command in
            XCTAssertEqual(command, ["op": "profile", "name": "Ana Maria"])
        }
        XCTAssertEqual(removal, .complete)
        let updated = try file.read(name: old)
        XCTAssertNil(updated.photo)
        XCTAssertEqual(updated.name, "Ana Maria")
        XCTAssertTrue(updated.destinations.isEmpty)
    }

    @MainActor
    func testAnInterruptedCombinedEditResumesWithTheAlreadyAuthorizedNewPhoto() throws {
        let account = UUID(), key = SymmetricKey(size: .bits256), salt = Data(repeating: 5, count: 16)
        let peer = DirectIdentity(environment: UUID(), profile: UUID(), conversation: UUID())
        let file = ProfilePhotoFile(account: account, key: key, salt: salt)
        let url = try file.location()
        defer { try? FileManager.default.removeItem(at: url) }
        let photo = try XCTUnwrap(ProfilePhoto.encode(image()))
        let edit = ProfileEdit(session: UUID(), account: account, previousName: "Ana",
                               current: try file.read(name: "Ana"), name: "Eva", photo: photo,
                               recipients: [peer], removeUnreadable: false, confirmPhotoAgain: false)
        _ = try file.save(edit, permit: ProfilePermit())
        let staged = try file.advance(revision: edit.id, identity: peer, legacy: false) { command in
            XCTAssertEqual(command["op"], "profile")
            XCTAssertEqual(command["name"], "Ana")
            XCTAssertTrue(command["image"] == photo.dataURL)
        }
        XCTAssertEqual(staged, .more)
        XCTAssertThrowsError(try file.advance(revision: edit.id, identity: peer, legacy: false) { command in
            XCTAssertEqual(command["op"], "publish_name")
            XCTAssertEqual(command["name"], "Eva")
            XCTAssertTrue(command["image"] == photo.dataURL)
            throw PairedFailure.uncertain
        })
        let resumed = ProfilePhotoFile(account: account, key: key, salt: salt)
        let recovered = try resumed.advance(revision: edit.id, identity: peer, legacy: false) { command in
            XCTAssertEqual(command, ["op": "publish_name", "expected": "Eva", "name": "Eva"])
        }
        XCTAssertEqual(recovered, .complete)
        XCTAssertEqual(try file.read(name: "Ana").name, "Eva")
        XCTAssertTrue(try file.read(name: "Ana").destinations.isEmpty)
    }
}
