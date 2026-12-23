import Foundation
import XCTest
@testable import XauXatNext

final class VoiceStealthTests: XCTestCase {
    func testMissingModelRefusesToProcess() {
        XCTAssertThrowsError(try XauVoiceStealth(url: nil))
    }

    func testBundledVoiceModelConsumesConsecutiveBlocks() throws {
        XCTAssertNotNil(Bundle.main.url(forResource: "LLVC-LICENSE", withExtension: "txt"))
        let converter = try XauVoiceStealth()
        let count = XauVoiceStealth.frames
        var result = [Float](repeating: .nan, count: count)
        for block in 0..<4 {
            let input: [Float] = (0..<count).map { frame in
                let seconds = Double(block * count + frame) / 16_000.0
                return Float(0.125 * sin(2 * Double.pi * 220 * seconds))
            }
            try input.withUnsafeBufferPointer { source in
                try result.withUnsafeMutableBufferPointer { destination in
                    try converter.convert(XCTUnwrap(source.baseAddress), into: XCTUnwrap(destination.baseAddress))
                }
            }
            XCTAssertTrue(result.allSatisfy { $0.isFinite && abs($0) <= 0.901 })
            XCTAssertNotEqual(input, result)
        }
    }
}
