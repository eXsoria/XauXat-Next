import AVFoundation
import XCTest
@testable import XauXatNext

final class InviteCameraTests: XCTestCase {
    // No camera permission or real frames. Wait for the worker and then
    // drain the main callbacks it submitted, including the final detach.
    private final class Capture: InviteCameraSource {
        let session = AVCaptureSession()
        let started = XCTestExpectation(description: "Capture started")
        let drained = XCTestExpectation(description: "Teardown drained")
        let resume = DispatchSemaphore(value: 0)
        private var queue: DispatchQueue?
        private var report: (@Sendable (InviteCameraResult) -> Void)?

        func start(on queue: DispatchQueue, report: @escaping @Sendable (InviteCameraResult) -> Void) {
            XCTAssertFalse(Thread.isMainThread)
            self.queue = queue
            self.report = report
            started.fulfill()
            guard resume.wait(timeout: .now() + 5) == .success else {
                XCTFail("Startup did not resume")
                return
            }
            report(.success("synthetic"))
            report(.failure(.camera))
        }

        func stop() {
            XCTAssertFalse(Thread.isMainThread)
            report?(.failure(.camera))
            queue?.async { [drained] in
                DispatchQueue.main.async { drained.fulfill() }
            }
        }
    }

    @MainActor
    func testOpeningPickerDuringStartupDefersDetachAndDropsLateResults() async {
        let source = Capture()
        let view = XauInviteCamera.Preview()
        let coordinator = XauInviteCamera.Coordinator({ _ in XCTFail("Late result") }, source: source)
        coordinator.start(view)
        await fulfillment(of: [source.started], timeout: 5)
        XauInviteCamera.dismantleUIView(view, coordinator: coordinator)
        XCTAssertTrue(view.preview.session === source.session)
        source.resume.signal()
        await fulfillment(of: [source.drained], timeout: 5)
        XCTAssertNil(view.preview.session)
    }

    @MainActor
    func testReadingCodeCanImmediatelyRemoveCameraExactlyOnce() async {
        let source = Capture()
        let view = XauInviteCamera.Preview()
        var delivered = 0
        var coordinator: XauInviteCamera.Coordinator!
        coordinator = XauInviteCamera.Coordinator({ result in
            XCTAssertTrue(Thread.isMainThread)
            XCTAssertEqual(result, .success("synthetic"))
            delivered += 1
            XauInviteCamera.dismantleUIView(view, coordinator: coordinator)
        }, source: source)
        source.resume.signal()
        coordinator.start(view)
        await fulfillment(of: [source.drained], timeout: 5)
        XCTAssertEqual(delivered, 1)
        XCTAssertNil(view.preview.session)
    }
}
