import Foundation
import XCTest
@testable import XauXatNext

final class VoiceEffectTests: XCTestCase {
    func testPlusAndUnsupportedSelectionsNeverFallBackToOriginal() {
        let effects = XauVoiceEffect.filters(plus: true)
        XCTAssertEqual(effects.compactMap(\.pitch), [-420, 320, -700, 610])
        XCTAssertEqual(XauVoiceEffect.filters(plus: false), [.veil])
        for (preset, background, plus) in [
            ("stealth", "off", true), ("hollow", "off", false), ("veil", "traffic", false),
            ("unknown", "off", true), ("natural", "off", true)
        ] {
            XCTAssertEqual(XauVoiceEffect.selection(enabled: true, preset: preset, background: background,
                                                    plus: plus), .unavailable)
        }
        XCTAssertEqual(XauVoiceEffect.selection(enabled: false, preset: "veil", background: "off", plus: false), .natural)
        XCTAssertEqual(XauVoiceEffect.selection(enabled: true, preset: "veil", background: "off", plus: false), .veil)
        XCTAssertEqual(XauVoiceEffect.limit(-0.2), -0.317, accuracy: 0.001)
        XCTAssertLessThan(XauVoiceEffect.limit(1), 0.9)
    }

    func testOnlyMatchingRenderCanBePreviewedAndSent() throws {
        let source = XauPickedAttachment(name: "voice.m4a", kind: "voice", data: Data([1]), preview: nil, duration: 7)
        var draft = XauVoiceDraft(source: source, effect: .veil)
        let first = draft.revision
        XCTAssertNil(draft.playable)
        XCTAssertFalse(draft.apply(source.data, revision: first))
        XCTAssertFalse(draft.apply(Data(), revision: first))
        XCTAssertNil(draft.playable)
        XCTAssertTrue(draft.apply(Data([2]), revision: first))
        XCTAssertEqual(draft.playable?.data, Data([2]))
        XCTAssertEqual(draft.source.data, source.data)
        draft.select(.wisp)
        XCTAssertFalse(draft.apply(Data([2]), revision: first))
        XCTAssertNil(draft.playable)
        XCTAssertTrue(draft.apply(Data([3]), revision: draft.revision))
        XCTAssertEqual(draft.playable?.duration, 7)
        XCTAssertEqual(draft.playable?.data, Data([3]))
        draft.select(.unavailable)
        XCTAssertFalse(draft.apply(Data([4]), revision: draft.revision))
        XCTAssertNil(draft.playable)
        XCTAssertEqual(draft.source.data, source.data)
        draft.select(.natural)
        XCTAssertEqual(draft.playable?.data, source.data)
    }
}
