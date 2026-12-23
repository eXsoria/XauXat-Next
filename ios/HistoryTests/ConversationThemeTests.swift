import Foundation
import XCTest
@testable import XauXatNext

final class ConversationThemeTests: XCTestCase {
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
}
