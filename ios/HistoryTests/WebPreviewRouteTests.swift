import Foundation
import Network
import XCTest
@testable import XauXatNext

final class WebPreviewRouteTests: XCTestCase {
    @MainActor
    func testMissingRouteHasNoDirectFallback() throws {
        guard #available(iOS 17.0, *) else { throw XCTSkip("As prévias requerem iOS 17.") }
        XCTAssertThrowsError(try XauPreviewTor.configuration(port: 0))
        let session = try XauPreviewTor.configuration(port: 1)
        XCTAssertEqual(session.proxyConfigurations.count, 1)
        XCTAssertEqual(session.proxyConfigurations.first?.allowFailover, false)
        XCTAssertNil(session.httpCookieStorage)
        XCTAssertNil(session.urlCache)
        XCTAssertNil(session.urlCredentialStorage)
    }
}
