import Foundation
import XCTest
@testable import XauXatNext

final class VoiceEffectTests: XCTestCase {
    func testPlusAndUnsupportedSelectionsNeverFallBackToOriginal() {
        let effects = XauVoiceEffect.filters(plus: true)
        XCTAssertEqual(effects.compactMap(\.pitch), [-420, 320, -700, 610])
        XCTAssertEqual(XauVoiceEffect.filters(plus: false), [.veil, .stealth])
        XCTAssertTrue(effects.contains(.stealth))
        for (preset, background, plus) in [
            ("hollow", "off", false), ("veil", "unknown", false),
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

    func testStealthHasNoPitchFallbackAndNeverExposesUnrenderedAudio() {
        let selection = XauVoiceEffect.selection(enabled: true, preset: "stealth", background: "rain", plus: false)
        XCTAssertTrue(selection.usesModel && selection.requiresRendering)
        XCTAssertNil(selection.pitch)
        XCTAssertEqual(selection.ambience, .rain)
        let source = XauPickedAttachment(name: "voice.m4a", kind: "voice", data: Data([1]), preview: nil, duration: 7)
        var draft = XauVoiceDraft(source: source, effect: selection)
        let revision = draft.revision
        XCTAssertFalse(draft.apply(source.data, revision: revision))
        XCTAssertNil(draft.playable)
        XCTAssertEqual(draft.source.data, source.data)
        XCTAssertTrue(draft.apply(Data([2]), revision: revision))
        XCTAssertEqual(draft.playable?.data, Data([2]))
    }

    func testChangingAmbienceInvalidatesTheEntirePreview() {
        let rain = XauVoiceEffect.selection(enabled: true, preset: "veil", background: "rain", plus: false)
        let outside = XauVoiceEffect.selection(enabled: true, preset: "veil", background: "traffic", plus: false)
        XCTAssertEqual(rain.ambience, .rain)
        XCTAssertEqual(outside.ambience, .traffic)
        let source = XauPickedAttachment(name: "voice.m4a", kind: "voice", data: Data([1]), preview: nil, duration: 7)
        var draft = XauVoiceDraft(source: source, effect: rain)
        let old = draft.revision
        XCTAssertTrue(draft.apply(Data([2]), revision: old))
        draft.select(outside)
        XCTAssertNil(draft.playable)
        XCTAssertFalse(draft.apply(Data([3]), revision: old))
        XCTAssertEqual(source.data, draft.source.data)
        XCTAssertEqual(XauVoiceEffect.selection(enabled: false, preset: "veil", background: "rain", plus: false), .natural)
    }

    func testAmbienceIsBoundedAndContinuousAcrossAudioBlocks() {
        func mix(_ mode: XauVoiceAmbience, _ blockSize: Int) -> [Float] {
            var mixer = XauVoiceAmbience.Mixer()
            let count = 96_181
            var samples = [Float](repeating: 0, count: count)
            samples.withUnsafeMutableBufferPointer { all in
                for start in stride(from: 0, to: count, by: blockSize) {
                    let part = UnsafeMutableBufferPointer(rebasing: all[start..<min(start + blockSize, count)])
                    mixer.mix(part, ambience: mode, framesRemaining: Int64(count - start))
                }
            }
            return samples
        }
        XCTAssertTrue(mix(.off, 4096).allSatisfy { $0 == 0 })
        for mode in [XauVoiceAmbience.rain, .traffic] {
            let mixed = mix(mode, 4096)
            XCTAssertEqual(mixed, mix(mode, 208))
            XCTAssertTrue(mixed.allSatisfy { $0.isFinite && abs($0) <= 0.1 })
            XCTAssertTrue(mixed.contains { abs($0) > 0.01 })
            XCTAssertEqual(mixed.first, 0)
            XCTAssertEqual(mixed.last, 0)
        }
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
