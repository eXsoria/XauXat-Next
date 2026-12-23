import XCTest
@testable import XauXatNext

final class PersonalAddressTests: XCTestCase {
    func testManualSelectionKeepsOriginalBytesAndRejectsGroupPayloads() {
        let query = "#/?v=1-7&smp=smp%3A%2F%2Fexample.invalid%2Fqueue%23%2F%3Fv%3D4%26q%3Dc"
        let key = String(repeating: "A", count: 43)
        let address = "https://smp9.simplex.im/a#" + key
        let custom = "simplex:/a#" + key
        for link in ["simplex:/contact" + query, "https://simplex.chat/contact/" + query,
                     address, custom + "?h=smp9.simplex.im&p=443", address + "?h=smp9.simplex.im"] {
            XCTAssertEqual(PersonalAddress.operation(for: link), "request_contact")
        }
        for link in ["simplex:/invitation" + query, "simplex:/contact#/?v=7",
                     "https://simplex.chat.invalid/contact" + query, "simplex:/contact" + query + "&data=group",
                     custom, custom + "?h=", address + "&", address + "?h=x&h=y", address + "?data=group",
                     address + "#", String(address.dropLast()) + "B", "https://user@smp9.simplex.im/a#" + key] {
            XCTAssertFalse(PersonalAddress.matches(link))
        }
        XCTAssertEqual(PersonalAddress.operation(for: "simplex:/invitation" + query), "join")
    }
}
