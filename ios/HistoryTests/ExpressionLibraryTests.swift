import CryptoKit
import Foundation
import XCTest
@testable import XauXatNext

final class ExpressionLibraryTests: XCTestCase {
    @MainActor
    func testLocalLibraryAndDirectAttachmentFormats() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = SymmetricKey(size: .bits256)
        let permit = ProfilePermit()
        let library = try XauXatExpressionLibrary(directory: directory, key: key, permit: permit)
        try library.seedIfNeeded()
        let sticker = try XCTUnwrap(library.items.first { $0.kind == .sticker })
        let sound = try XCTUnwrap(library.items.first { $0.kind == .sound })
        for item in [sticker, sound] {
            let bytes = try library.data(for: item)
            let file = try item.attachment(data: bytes)
            let upload = try ConversationAttachment.upload(file, caption: "")
            XCTAssertEqual(upload.caption, "")
            XCTAssertEqual(upload.kind, item.kind == .sticker ? "image" : "voice")
            XCTAssertFalse(upload.name.contains(item.id.uuidString))
            XCTAssertEqual(upload.data, bytes)
            if item.kind == .sticker {
                XCTAssertTrue(upload.name.hasSuffix(".png"))
                XCTAssertNotNil(ConversationAttachment.previewBytes(upload.preview))
                try await library.importSticker(bytes)
            } else {
                XCTAssertTrue(upload.name.hasSuffix(".m4a"))
                XCTAssertEqual(upload.duration, item.duration)
                XCTAssertNil(upload.preview)
            }
        }
        try library.markUsed(sound)
        try library.toggleFavorite(sound)
        let received = try library.data(for: sticker)
        let count = library.items.count
        try library.favoriteSticker(received)
        try library.favoriteSticker(received)
        XCTAssertEqual(library.items.count, count)
        try library.toggleFavorite(sticker)
        XCTAssertFalse(library.items.contains { $0.id == sticker.id && $0.favorite })
        try library.favoriteSticker(received)
        let reloaded = try XauXatExpressionLibrary(directory: directory, key: key, permit: permit)
        XCTAssertTrue(reloaded.items.contains { $0.id == sticker.id && $0.favorite })
        XCTAssertTrue(reloaded.items.contains { $0.id == sound.id && $0.lastUsed != nil && $0.favorite })
        XCTAssertTrue(reloaded.items.contains { $0.kind == .sticker && !$0.builtin })
        XCTAssertThrowsError(try XauXatExpressionLibrary(directory: directory, key: .init(size: .bits256),
                                                       permit: ProfilePermit()))
        permit.revoke()
        XCTAssertThrowsError(try library.data(for: sound))
        XCTAssertThrowsError(try library.toggleFavorite(sticker))
        XCTAssertThrowsError(try library.favoriteSticker(received))
    }
}
