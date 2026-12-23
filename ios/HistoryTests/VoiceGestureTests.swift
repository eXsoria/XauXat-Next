import Foundation
import XCTest
@testable import XauXatNext

final class VoiceGestureTests: XCTestCase {
    func testReleaseMeasuresActualRecordingAndDelayedPermissionCannotRestartIt() throws {
        var interaction = VoiceRecordingInteraction()
        let old = try XCTUnwrap(interaction.begin())
        XCTAssertEqual(interaction.release(), .cancel)
        interaction.reset()
        let next = try XCTUnwrap(interaction.begin())
        XCTAssertFalse(interaction.started(old, at: 20))
        XCTAssertTrue(interaction.started(next, at: 30))
        XCTAssertEqual(interaction.release(touch: .init(beganAt: 27, endedAt: 30.1)), .cancel)
        XCTAssertEqual(interaction.release(touch: .init(beganAt: 27, endedAt: 30.5)), .finish)
        XCTAssertEqual(interaction.move(x: -92, y: -10), .cancel)
        XCTAssertEqual(interaction.move(x: -12, y: -80), .lock)
        XCTAssertEqual(interaction.release(), .none)
        interaction.prepareToFinish()
        XCTAssertFalse(interaction.started(next, at: 32))
        interaction.finish()
        XCTAssertFalse(interaction.active)
    }
}
