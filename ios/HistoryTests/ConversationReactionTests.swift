import XCTest
@testable import XauXatNext

final class ConversationReactionTests: XCTestCase {
    typealias JSON = [String: Any]
    typealias Row = XauHistory.Message
    typealias Emoji = ConversationReactions.Emoji
    private let id = Data(repeating: 71, count: 16).base64EncodedString()

    private func entry(_ symbol: String, mine: Bool = false, peer: Bool = true) -> JSON {
        ["emoji": symbol, "mine": mine, "peer": peer]
    }

    private func row(_ entries: [JSON] = [], state: Int = 0, enabled: Bool = true,
                     pending: Bool = false) -> JSON {
        ["id": id, "text": "Olá", "state": state, "reactions": entries,
         "can_react": enabled, "reaction_pending": pending]
    }

    private func snapshot(_ wire: [JSON]) throws -> [Row] {
        let data = try JSONSerialization.data(withJSONObject: [
            "phase": "active", "link": "", "name": "Pessoa", "rows": wire
        ])
        return try PairedSnapshot(data: data).rows
    }

    func testMenuOrderAndLegacySnapshot() throws {
        let legacy: JSON = ["id": id, "text": "Olá", "state": 0]
        let rows = try snapshot([legacy, row(state: 5)])
        XCTAssertTrue(rows[0].reactions.available.isEmpty)
        XCTAssertEqual(rows[1].reactions.available.map(\.glyph), ["👍", "👎", "😀", "😂", "😢", "❤️", "🚀", "✅"])
        for emoji in Emoji.allCases {
            let change = try XCTUnwrap(rows[1].reactions.change(emoji, on: rows[1].rowID))
            XCTAssertEqual(change.command(in: rows)?["emoji"], emoji.rawValue)
        }
        XCTAssertEqual(Array(Emoji.heart.rawValue.unicodeScalars), ["\u{2764}"])
    }

    func testOwnershipAndDirectionAreIndependentWithCollidingIDs() throws {
        let rows = try snapshot([
            row([entry("❤️"), entry("😢", mine: true, peer: false)]),
            row([entry("❤", mine: true)], state: 7)
        ])
        XCTAssertEqual(rows[0].reactions.entries.map(\.total), [1, 1])
        XCTAssertEqual(rows[1].reactions.entries.map(\.total), [2])
        XCTAssertTrue(rows[0].reactions.available.contains(.heart))
        XCTAssertFalse(rows[0].reactions.available.contains(.sad))
        let add = try XCTUnwrap(rows[0].reactions.change(.heart, on: rows[0].rowID))
        let remove = try XCTUnwrap(rows[1].reactions.change(.heart, on: rows[1].rowID))
        XCTAssertEqual(add.command(in: rows),
                       ["op": "react", "id": id, "direction": "received", "emoji": "❤", "action": "add"])
        XCTAssertEqual(remove.command(in: rows),
                       ["op": "react", "id": id, "direction": "sent", "emoji": "❤", "action": "remove"])
        XCTAssertNil(add.command(in: [rows[1]]))
        XCTAssertNil(remove.command(in: [rows[0]]))
    }

    func testThreePerPersonAndRemovingAtTheLimit() throws {
        let theirs = [entry("👍"), entry("😀"), entry("🚀")]
        let mine = ["👎", "❤", "✅"].map { entry($0, mine: true, peer: false) }
        let rows = try snapshot([row(theirs), row(theirs + mine, state: 6)])
        XCTAssertEqual(rows[0].reactions.available.count, 8)
        XCTAssertEqual(rows[1].reactions.entries.count, 6)
        XCTAssertTrue(rows[1].reactions.available.isEmpty)
        XCTAssertNil(rows[1].reactions.change(.up, on: rows[1].rowID))
        let remove = try XCTUnwrap(rows[1].reactions.change(.check, on: rows[1].rowID))
        XCTAssertEqual(remove.command(in: rows)?["action"], "remove")
    }

    func testLateTapsCannotToggleAgainOrBypassPendingAndPermission() throws {
        let theirs = [entry("😂")]
        let both = [entry("😂", mine: true)]
        let before = try snapshot([row(theirs)])[0]
        let after = try snapshot([row(both)])[0]
        let add = try XCTUnwrap(before.reactions.change(.laugh, on: before.rowID))
        let remove = try XCTUnwrap(after.reactions.change(.laugh, on: after.rowID))
        XCTAssertNil(add.command(in: [after]))
        XCTAssertNil(remove.command(in: [before]))
        XCTAssertNil(remove.command(in: []))
        for stale in [row(theirs, pending: true), row(both, pending: true),
                      row(theirs, enabled: false), row(both, enabled: false)] {
            let current = try snapshot([stale])
            XCTAssertEqual(current[0].reactions.entries.count, 1)
            XCTAssertTrue(current[0].reactions.available.isEmpty)
            XCTAssertNil(add.command(in: current))
            XCTAssertNil(remove.command(in: current))
        }
    }

    func testInvalidCountsCannotProduceDuplicateBadgesOrCommands() throws {
        let four = ["👍", "👎", "😂", "😢"]
        for invalid in [[entry("❤"), entry("❤️", mine: true)], [entry("unknown")],
                        [entry("✅", peer: false)], four.map { entry($0) },
                        four.map { entry($0, mine: true, peer: false) }] {
            let message = try snapshot([row(invalid)])[0]
            XCTAssertEqual(message.displayText, "Olá")
            XCTAssertTrue(message.reactions.entries.isEmpty)
            XCTAssertTrue(message.reactions.available.isEmpty)
        }
    }

    func testPendingEditsProtectedAndUnsentMessages() throws {
        let now = Date(timeIntervalSince1970: 1_000)
        var sent = row(state: 5, pending: true)
        sent["editable_until"] = 1_005
        let pending = try snapshot([sent])[0]
        XCTAssertTrue(pending.reactions.pending)
        XCTAssertFalse(pending.canEdit(at: now))
        sent["reaction_pending"] = false
        XCTAssertTrue(try snapshot([sent])[0].canEdit(at: now))
        sent["edited"] = true
        sent["edit_pending"] = true
        XCTAssertTrue(try snapshot([sent])[0].reactions.available.isEmpty)

        var protected = row([entry("👍")])
        protected["text"] = "🔒 XauXat protected content. Update XauXat to unlock it. xauxat-code-lock:v1:abc"
        for wire in [protected] + (1...4).map({ row([entry("👍")], state: $0) }) {
            let value = try snapshot([wire])[0]
            XCTAssertTrue(value.reactions.entries.isEmpty)
            XCTAssertTrue(value.reactions.available.isEmpty)
        }
    }
}
