import Foundation
import XCTest
@testable import XauXatNext

final class XauCodeTextTests: XCTestCase {
    func testFormAndSelectedEnvelopeStaySeparateFromTheDraft() throws {
        var form = XauCodeForm()
        form.code = "sintético"
        XCTAssertNotNil(form.problem(media: false))
        form.confirmation = form.code
        XCTAssertNil(form.problem(media: true))
        XCTAssertNotNil(form.problem(media: false))
        form.text = "Exemplo"
        form.destroy = true
        form.limit = nil
        XCTAssertFalse(form.destroy)
        XCTAssertNil(form.problem(media: false))
        form.confirmation = "outra confirmação"
        XCTAssertNotNil(form.problem(media: false))

        let json = #"{"kdf":"pbkdf2-sha256","kdfIterations":210000,"kind":"text","maxAttempts":3,"salt":"AQEBAQEBAQEBAQEBAQEBAQ==","sealedPayload":"AwMDAwMDAwMDAwMDTkLAnjiQHtRNCo71YtnhyFR5vKaIReRo4XGbcHnhK2fKjTt0VHPlJSMFPm0SD0Pjusrw0CeOK97zmsmguzfkUHJcPmhV","version":1}"#
        let wire = try XauCodeEnvelope.decode(Data(json.utf8)).wireText()
        let target = XauCodeText<String, String>(owner: UUID(), ticket: UUID(), destination: "A")
        XCTAssertNil(target.opening("B", text: form.text))
        XCTAssertNil(target.opening("B", text: XauCodeEnvelope.fileWireText(kind: .image)))
        let reading = try XCTUnwrap(target.opening("B", text: wire))
        XCTAssertNil(target.envelope)
        XCTAssertEqual(reading.owner, target.owner)
        XCTAssertEqual(reading.ticket, target.ticket)
        XCTAssertTrue(reading.matches("B", text: wire))
        XCTAssertFalse(reading.matches("C", text: wire))
        XCTAssertFalse(reading.matches("B", text: wire + " "))
        XCTAssertFalse(reading.matches("B", text: nil))
    }
}
