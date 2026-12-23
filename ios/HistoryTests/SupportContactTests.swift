import XCTest
@testable import XauXatNext

final class SupportContactTests: XCTestCase {
    func testOnlyTheConfiguredPersonalAddressCanSelectASupportThread() {
        let link = "https://smp4.simplex.im/a#" + String(repeating: "A", count: 43)
        let encoded = Data(link.utf8).base64EncodedString()
        XCTAssertEqual(SupportContact.decode(encoded), link)
        let request = ["op": "request_contact", "link": link, "name": "Pessoa"]
        XCTAssertTrue(SupportContact.approved(by: request, address: link))
        XCTAssertFalse(SupportContact.approved(by: request, address: nil))
        XCTAssertFalse(SupportContact.approved(by: ["op": "confirm", "name": "Apoio"], address: link))
        XCTAssertFalse(SupportContact.approved(by: request, address: link.replacingOccurrences(of: "smp4", with: "smp5")))
        for value in [link + "?h=smp4.simplex.im", link + "\n", link + "#", link + "=",
                      link.replacingOccurrences(of: "//", with: "//person@"),
                      link.replacingOccurrences(of: ".im", with: ".im.invalid"),
                      link.replacingOccurrences(of: "smp4", with: "smp"),
                      link.replacingOccurrences(of: "/a#", with: "/i#")] {
            XCTAssertNil(SupportContact.decode(Data(value.utf8).base64EncodedString()))
        }
    }
}
