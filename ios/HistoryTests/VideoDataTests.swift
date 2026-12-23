import Foundation
import XCTest
@testable import XauXatNext

final class VideoDataTests: XCTestCase {
    func testReadsOnlyTheRequestedRangeFromTheSelectedFile() throws {
        let bytes = Data("....ftypqt  ____0123456789".utf8)
        let video = try XCTUnwrap(XauVideoData(bytes))
        XCTAssertTrue(video.quickTime)
        XCTAssertEqual(video.slice(requested: 16, length: 5, current: 18, untilEnd: false), Data("234".utf8))
        XCTAssertEqual(video.slice(requested: 20, length: Int.max, current: 21, untilEnd: false), Data("56789".utf8))
        XCTAssertEqual(video.slice(requested: 23, length: 0, current: 24, untilEnd: true), Data("89".utf8))
        XCTAssertNil(video.slice(requested: 16, length: 2, current: 20, untilEnd: false))
        XCTAssertNil(video.slice(requested: 0, length: 2, current: Int64.max, untilEnd: true))
        XCTAssertNil(XauVideoData(Data("#EXTM3U\n#EXTINF:5".utf8)))
    }
}
