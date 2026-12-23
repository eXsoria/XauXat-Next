import Foundation
import XCTest
@testable import XauXatNext

final class ExpressionIndexTests: XCTestCase {
    func testPendingExpressionRequiresTheSameGroupProfileAndUnlockedCollection() {
        let owner = UUID(), session = UUID(), collection = UUID()
        func target(_ id: String = "G", _ profile: UUID? = nil, reopening: Bool = false,
                    switchedLibrary: Bool = false) -> XauGroupExpressionTarget {
            .init(owner: profile ?? owner, room: id, session: reopening ? UUID() : session,
                  collection: switchedLibrary ? UUID() : collection)
        }
        let chosen = target()
        XCTAssertTrue(chosen.accepts("image", current: target()))
        XCTAssertTrue(chosen.accepts("voice", current: target()))
        XCTAssertFalse(chosen.accepts("video", current: target()))
        XCTAssertFalse(chosen.accepts("image", current: target("G2")))
        XCTAssertFalse(chosen.accepts("voice", current: target("G", UUID())))
        XCTAssertFalse(chosen.accepts("voice", current: target(reopening: true)))
        XCTAssertFalse(chosen.accepts("image", current: target(switchedLibrary: true)))
        XCTAssertFalse(chosen.accepts("voice", current: nil))
    }

    func testPacksSearchAndRecentsStayWithinKindAfterReopening() throws {
        let tone = XauXatExpression(id: UUID(), kind: .sound, title: "Pop", builtin: true, duration: 1,
                                    lastUsed: Date(timeIntervalSince1970: 17))
        let image = XauXatExpression(id: UUID(), kind: .sticker, title: "Pop", builtin: false, duration: 0,
                                     favorite: true, lastUsed: Date(timeIntervalSince1970: 22))
        let track = XauXatExpression(id: UUID(), kind: .sound, title: "Pop novo", builtin: false, duration: 4,
                                     favorite: true, lastUsed: Date(timeIntervalSince1970: 29))
        let unused = XauXatExpression(id: UUID(), kind: .sound, title: "Boing", builtin: true, duration: 1)
        let manifest = try JSONEncoder().encode([tone, image, track, unused])
        let items = try JSONDecoder().decode([XauXatExpression].self, from: manifest)
        func sounds(_ pack: String, _ query: String = "") -> [XauXatExpression] {
            XauXatExpression.visible(items, kind: .sound, pack: pack, query: query)
        }
        XCTAssertEqual(sounds("recent"), [track, tone])
        XCTAssertEqual(sounds("favorites", "pOP"), [track])
        XCTAssertEqual(sounds("favorites", "Boing"), [])
        XCTAssertEqual(sounds("mine"), [track])
        XCTAssertEqual(sounds("builtin"), [tone, unused])
        XCTAssertEqual(sounds("all", "POP"), [tone, track])
        XCTAssertEqual(XauXatExpression.visible(items, kind: .sticker, pack: "favorites", query: ""), [image])
    }
}
