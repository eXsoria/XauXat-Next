import XCTest
@testable import XauXatNext

final class XauAppReleaseTests: XCTestCase {
    func testSupportCopyOnlyIncludesTheReleaseAndBuildNumbers() {
        var info = ["CFBundleShortVersionString": "2.0", "CFBundleVersion": "123",
                    "XauXatCallRelaysBase64": "excluded", "CFBundleIdentifier": "synthetic.id"]
        XCTAssertEqual(XauAppRelease(info: info).summary, "XauXat v2.0 (123)")
        info["CFBundleVersion"] = "123\nother"
        XCTAssertNil(XauAppRelease(info: info).summary)
        info.removeValue(forKey: "CFBundleVersion")
        XCTAssertEqual(XauAppRelease(info: info).version, "v2.0")
        XCTAssertNil(XauAppRelease(info: info).summary)
    }
}
