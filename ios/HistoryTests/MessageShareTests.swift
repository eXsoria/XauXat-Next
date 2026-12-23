import XCTest
import UIKit
import UniformTypeIdentifiers
@testable import XauXatNext

final class MessageShareTests: XCTestCase {
    @MainActor
    func testCopyUsesAnExpiringLocalTextItemOnly() async {
        let now = Date(timeIntervalSince1970: 1_000)
        let share = MessageShare { "Um texto" }
        var count = 0
        share.copy(now: now) { items, options in
            count += 1
            XCTAssertEqual(items.count, 1)
            XCTAssertEqual(items.first as? [String: String], ["public.utf8-plain-text": "Um texto"])
            XCTAssertEqual(options.count, 2)
            XCTAssertEqual(options[.localOnly] as? Bool, true)
            XCTAssertEqual(options[.expirationDate] as? Date, now.addingTimeInterval(300))
        }
        XCTAssertEqual(count, 1)
        share.cancel()
        share.copy { _, _ in XCTFail("Cancelled copy") }
    }

    @MainActor
    private func load(_ provider: NSItemProvider) async -> Data? {
        await withCheckedContinuation { continuation in
            _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.utf8PlainText.identifier) { data, _ in
                continuation.resume(returning: data)
            }
        }
    }

    @MainActor
    func testShareControllerOmitsUnrestrictedCopyAndOffersOnlySelectedText() async {
        let text = "Olá\n👋"
        let share = MessageShare { text }
        let controller = share.controller()
        XCTAssertEqual(controller.excludedActivityTypes, [.copyToPasteboard])
        let provider = share.provider()
        XCTAssertEqual(provider.registeredTypeIdentifiers, [UTType.utf8PlainText.identifier])
        XCTAssertNil(provider.suggestedName)
        let data = await load(provider)
        XCTAssertEqual(data, Data(text.utf8))
        share.cancel()
    }

    @MainActor
    func testShareRechecksAfterPresentationAndCancellationIsFinal() async {
        var body: String? = "A"
        let share = MessageShare { body }
        XCTAssertTrue(share.available)
        let pending = share.provider()
        body = nil
        XCTAssertFalse(share.available)
        let revoked = await load(pending)
        XCTAssertNil(revoked)
        share.copy { _, _ in XCTFail("Unavailable copy") }
        body = "A"
        XCTAssertFalse(share.available)
        let newRequest = MessageShare { "A" }
        let cancelled = newRequest.provider()
        newRequest.cancel()
        let stale = await load(cancelled)
        XCTAssertNil(stale)
        XCTAssertFalse(newRequest.available)
    }

    @MainActor
    func testUnopenedOrLockedSessionProvidesNoText() async throws {
        let chat = PairedConversation(access: nil)
        let session = chat.bookmark
        let row = XauHistory.Message(id: Data(repeating: 1, count: 16), text: "A", state: .received)
        let selection = try XCTUnwrap(ConversationExport(row))
        XCTAssertNil(chat.exportText(selection, in: session))
        let share = MessageShare { chat.exportText(selection, in: session) }
        let pending = share.provider()
        chat.lock()
        XCTAssertFalse(session === chat.bookmark)
        let result = await load(pending)
        XCTAssertNil(result)
        share.cancel()
    }
}
