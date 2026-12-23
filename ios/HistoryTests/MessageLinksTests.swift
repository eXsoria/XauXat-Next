import Foundation
import XCTest
@testable import XauXatNext

final class MessageLinksTests: XCTestCase {
    func testVisibleTextPreservesURLsAndSeparatesInvitesFromBrowserLinks() throws {
        let invite = "simplex:/invitation#/?v=8&smp=smp%3A%2F%2Fchat.invalid%2Fqueue&e2e=a%252B"
        let web = "https://example.invalid/article?q=1"
        let message = "Lê (\(web))! ✨\n\(invite)."
        let parts = MessageLinks.parse(message)
        XCTAssertEqual(parts.map(\.text).joined(), message)
        XCTAssertEqual(parts.compactMap(\.target), [.web(try XCTUnwrap(URL(string: web))), .invitation(invite)])
        var inbox = InvitationInbox()
        let owner = UUID()
        inbox.receiveFromChat(web, owner: owner)
        XCTAssertNil(inbox.pendingID)
        let signed = "https://example.invalid/i?xau_invite=test"
        inbox.receiveFromChat(signed, owner: owner)
        let id = try XCTUnwrap(inbox.pendingID)
        XCTAssertEqual(inbox.take(id, for: owner), signed)
    }

    func testNoExternalDestinationForProtectedOrEmbeddedInvitations() {
        let locked = "🔒 XauXat protected content. Update XauXat to unlock it.\nxauxat-code-lock:v1:https://example.invalid"
        XCTAssertTrue(MessageLinks.parse(locked).compactMap(\.target).isEmpty)
        for raw in ["https://simplex.chat/invitation#/?q=1", "simplex:/contact#/?q=1", "https://server.invalid/a#synthetic",
                    "https://server.invalid/i#synthetic", "https://xauxat.app/group-access?xau_group=test",
                    "https://server.invalid/i?xau_invite=test"] {
            XCTAssertEqual(MessageLinks.target(raw), .invitation(raw))
        }
        for raw in ["https://site.invalid/a?xau_invite=test", "https://site.invalid/?next=simplex%253A%252Ftest",
                    "https://site.invalid/?next=simplex%25253A%25252Ftest",
                    "https://site.invalid/?next=simplex%2525253A%2525252Ftest",
                    "https://simplex.chat@site.invalid", "file:///test", "http://simplex.chat/invitation#/?q=1",
                    "https://site.invalid/x?next=https%3A%2F%2Fserver.invalid%2Fi%23key",
                    "https://site.invalid/x?next=https%3A%2F%2Fserver.invalid%2Fa%23key",
                    "https://site.invalid/?next=smp%3A%2F%2Fq"] {
            XCTAssertNil(MessageLinks.target(raw))
        }
    }
}
