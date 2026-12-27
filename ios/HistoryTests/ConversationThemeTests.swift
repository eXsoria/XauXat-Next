import Foundation
import XCTest
@testable import XauXatNext

final class ConversationThemeTests: XCTestCase {
    func testProfileDefaultsNeverCopyPhotosIntoConversationsAndResetPerMode() throws {
        var profile = ConversationTheme()
        profile.light.wallpaper = .photograph(Data(repeating: 3, count: 40))
        profile.dark.wallpaper = .solid
        let reopened = try ConversationTheme.decode(profile.encoded())
        var chat = ConversationTheme()
        chat.apply(to: .dark) { $0.sent = .init(red: 17, green: 19, blue: 21) }
        XCTAssertEqual(chat.style(dark: false, inheriting: reopened), profile.light)
        XCTAssertEqual(chat.style(dark: true, inheriting: reopened), chat.dark)
        XCTAssertEqual(try ConversationTheme.decode(chat.encoded()).light, .init())
        chat.light.explicitArtwork = true
        XCTAssertEqual(chat.style(dark: false, inheriting: reopened).wallpaper, .artwork)
        chat.apply(to: .light) { $0 = .init() }
        XCTAssertEqual(chat.style(dark: false, inheriting: reopened), profile.light)
        XCTAssertEqual(chat.style(dark: false, inheriting: nil), ConversationTheme.Style())
        XCTAssertNotNil(chat.dark.sent)
    }

    func testModesRoundTripResetAndConversationScope() throws {
        let owner = UUID()
        let history = [UInt8](repeating: 4, count: 48)
        let active = ConversationTheme.context(owner: owner, history: history)
        XCTAssertEqual(active, ConversationTheme.context(owner: owner, history: history))
        XCTAssertNotEqual(active, ConversationTheme.context(owner: UUID(), history: history))
        var other = history
        other[47] = 5
        XCTAssertNotEqual(active, ConversationTheme.context(owner: owner, history: other))

        let photo = Data([0xff, 0xd8, 0xff, 0xd9])
        let nearBlack = ConversationTheme.RGB(red: 16, green: 24, blue: 32)
        var value = ConversationTheme()
        value.apply(to: .dark) {
            $0.wallpaper = .photograph(photo)
            $0.layout = .tile
            $0.scale = 125
        }
        value.apply(to: .light) { $0.wallpaper = .solid }
        value.apply(to: .both) { $0.sent = nearBlack }
        let stored = try value.encoded()
        var restored = try ConversationTheme.decode(stored)
        XCTAssertEqual(restored, value)
        XCTAssertEqual(restored.style(dark: false).wallpaper, .solid)
        XCTAssertEqual(restored.dark.bubbleColors, .init(sent: nearBlack))
        XCTAssertTrue(try XCTUnwrap(restored.dark.sent).needsLightInk)
        XCTAssertFalse(ConversationTheme.Style.bubble(dark: false, outgoing: true).needsLightInk)
        restored.apply(to: .light) { $0 = .init() }
        XCTAssertEqual(restored.light, .init())
        XCTAssertEqual(restored.dark, value.dark)
        restored.apply(to: .both) { $0 = .init() }
        XCTAssertEqual(try ConversationTheme.decode(restored.encoded()), ConversationTheme())

        restored.dark.wallpaper = .photograph(Data(count: ConversationTheme.photoLimit + 1))
        XCTAssertThrowsError(try restored.encoded())
        restored.dark = .init()
        restored.light.tint = 101
        XCTAssertThrowsError(try ConversationTheme.decode(PropertyListEncoder().encode(restored)))
    }

    // chatItemFrameColor in the original, apps/ios/Shared/Views/Chat/ChatItem/FramedItemView.swift.
    func testDefaultBubblesMatchTheOriginalAndFollowTheSentState() {
        typealias Style = ConversationTheme.Style
        typealias RGB = ConversationTheme.RGB
        XCTAssertEqual(Style.bubble(dark: true, outgoing: false), RGB(red: 38, green: 38, blue: 38))
        XCTAssertEqual(Style.bubble(dark: true, outgoing: true, sent: false), RGB(red: 64, green: 54, blue: 41))
        XCTAssertEqual(Style.bubble(dark: true, outgoing: true, sent: true), RGB(red: 20, green: 74, blue: 56))
        XCTAssertEqual(Style.bubble(dark: false, outgoing: false), RGB(red: 255, green: 255, blue: 255))
        XCTAssertEqual(Style.bubble(dark: false, outgoing: true, sent: false), RGB(red: 225, green: 215, blue: 198))
        XCTAssertEqual(Style.bubble(dark: false, outgoing: true, sent: true), RGB(red: 217, green: 253, blue: 211))
        // A received bubble has no pending tone.
        XCTAssertEqual(Style.bubble(dark: true, outgoing: false, sent: false),
                       Style.bubble(dark: true, outgoing: false, sent: true))
        // Previews and rows without a delivery state use the settled colour.
        XCTAssertEqual(Style.bubble(dark: false, outgoing: true), Style.bubble(dark: false, outgoing: true, sent: true))

        let sent: [XauHistory.State] = [.accepted, .delivered, .read]
        let pending: [XauHistory.State] = [.queued, .sending, .uncertain, .rejected, .received]
        for state in sent {
            XCTAssertTrue(XauHistory.Message(id: Data([1]), text: "A", state: state).wasSent)
        }
        for state in pending {
            XCTAssertFalse(XauHistory.Message(id: Data([1]), text: "A", state: state).wasSent)
        }
    }

    // Every view that knows a delivery state colours its bubble by it.
    func testBubblesThatKnowTheirStateDoNotClaimSent() {
        let pending = XauHistory.Message(id: Data([1]), text: "A", state: .queued)
        XCTAssertFalse(pending.bubbleSent(outgoing: true))
        XCTAssertTrue(pending.bubbleSent(outgoing: false), "a received bubble has no pending tone")
        XCTAssertTrue(XauHistory.Message(id: Data([1]), text: "A", state: .accepted).bubbleSent(outgoing: true))
        XCTAssertFalse(XauHistory.Message(id: Data([1]), text: "A", state: .rejected).bubbleSent(outgoing: true))

        typealias Row = GroupResponse.Row
        for state in ["queued", "sending", "uncertain", "cancelled"] {
            XCTAssertFalse(Row.bubbleSent(outgoing: true, state: state), state)
            XCTAssertTrue(Row.bubbleSent(outgoing: false, state: state), state)
        }
        XCTAssertTrue(Row.bubbleSent(outgoing: true, state: "accepted"))
        XCTAssertTrue(Row.bubbleSent(outgoing: true, state: nil))
    }

    func testASupportMessageStillBeingSentKeepsThePendingColour() throws {
        func message(_ state: String?, outgoing: Bool = true) throws -> GroupResponse.SupportMessage {
            var fields: [String: Any] = ["id": "m", "outgoing": outgoing, "text": "A"]
            if let state { fields["state"] = state }
            return try JSONDecoder().decode(GroupResponse.SupportMessage.self,
                                            from: JSONSerialization.data(withJSONObject: fields))
        }
        for state in ["queued", "sending", "uncertain", "cancelled"] {
            XCTAssertFalse(try message(state).bubbleSent, state)
        }
        XCTAssertTrue(try message("accepted").bubbleSent)
        XCTAssertTrue(try message(nil, outgoing: false).bubbleSent)
    }
}
