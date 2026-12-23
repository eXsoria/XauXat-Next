import Foundation
import XCTest
@testable import XauXatNext

final class CallInputTests: XCTestCase {
    func testCaptureRequiresCurrentGrantAndNeverFallsBackWhenMaskFails() {
        var input = XauCallInput()
        XCTAssertFalse(input.accepts(input.generation))
        input.activate(.original, muted: false)
        let raw = input.generation
        XCTAssertTrue(input.accepts(raw))
        let masked = XauCallVoice(effect: .stealth, ambience: .rain)
        input.activate(masked, muted: false)
        XCTAssertFalse(input.accepts(raw))
        let oldRoute = input.generation
        input.resetRoute()
        XCTAssertFalse(input.accepts(oldRoute))
        XCTAssertFalse(input.fail(oldRoute))
        XCTAssertTrue(input.accepts(input.generation))
        XCTAssertTrue(input.fail(input.generation))
        XCTAssertFalse(input.accepts(input.generation))
        XCTAssertEqual(input.voice, masked)
        input.activate(masked, muted: true)
        XCTAssertFalse(input.accepts(input.generation))
        XCTAssertTrue(input.playing)
        input.activate(masked, muted: false)
        let prior = input.generation
        input.suspend()
        XCTAssertFalse(input.playing || input.accepts(prior) || input.accepts(input.generation))
        input.activate(.original, muted: false)
        XCTAssertFalse(input.accepts(prior))
        input.activate(.init(effect: .unavailable, ambience: .off), muted: false)
        XCTAssertFalse(input.accepts(input.generation))
    }

    func testBackgroundTracksNativeRatePreservingChannelsAndOffIsSilent() {
        func samples(_ rate: Double, _ ambience: XauVoiceAmbience) -> [Int16] {
            var samples = [Int16](repeating: 0, count: Int(rate / 10) * 2)
            var mix = XauCallBackground(sampleRate: rate)
            samples.withUnsafeMutableBufferPointer { mix.mix($0, channels: 2, selection: ambience) }
            return samples
        }
        let rain = samples(48_000, .rain)
        XCTAssertTrue(samples(16_000, .off).allSatisfy { $0 == 0 })
        XCTAssertNotEqual(rain, samples(48_000, .traffic))
        XCTAssertTrue(rain.contains { $0 != 0 })
        XCTAssertTrue(stride(from: 0, to: rain.count, by: 2).allSatisfy { rain[$0] == rain[$0 + 1] })
        XCTAssertTrue(rain.allSatisfy { abs(Int($0)) < 3300 })
    }
}
