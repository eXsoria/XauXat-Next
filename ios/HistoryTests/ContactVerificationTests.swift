import XCTest
@testable import XauXatNext

final class ContactVerificationTests: XCTestCase {
    private let fixture = "12345 67890 12345 67890 12345 678"

    private func read(_ value: String) throws -> ContactVerification {
        let data = Data(value.utf8)
        return try ContactVerification(buffer: data + Data([0, 0]), size: Int64(data.count))
    }

    private func snapshot(_ verified: Bool? = nil, phase: String = "active") throws -> PairedSnapshot {
        var wire: [String: Any] = ["phase": phase, "name": "Ana", "rows": [], "link": "",
                                   "confirmation_pending": false]
        if phase == "blocked" { wire["revocation_pending"] = false }
        if let verified { wire["verified"] = verified }
        return try PairedSnapshot(data: JSONSerialization.data(withJSONObject: wire))
    }

    func testCanonicalQRAndSharedTextRoundTripWithoutTruncation() throws {
        let code = try read(fixture)
        XCTAssertEqual(code.code, fixture)
        XCTAssertEqual(code.lines, "12345 67890 12345 67890\n12345 678")
        let digits = fixture.replacingOccurrences(of: " ", with: "")
        for value in [code.code, digits, code.lines, code.lines.replacingOccurrences(of: "\n", with: "\r\n")] {
            XCTAssertEqual(try XauInviteQR.single([value, value], for: .verification), digits)
            XCTAssertThrowsError(try XauInviteQR.single([value]))
            let request = try code.request(.scanned(value), snapshot: snapshot())
            XCTAssertEqual(request, ["op":"verify", "code":digits])
        }
        XCTAssertEqual(try read("0").lines, "0")
        let maximum = String(repeating: "12345 ", count: 15) + "678"
        XCTAssertEqual(try read(maximum).code.utf8.count, ContactVerification.capacity)
    }

    func testVerificationScannerRejectsInvitesAmbiguityAndDecoratedInput() throws {
        let link = "simplex:/invitation#test"
        XCTAssertEqual(try XauInviteQR.single([link]), link)
        for raw in [[link], [link, fixture], [fixture, "1"], ["1\t2"], ["01"], ["+1"], ["1-2"],
                    ["١٢"], ["1\u{200B}2"], [""], ["  "], [String(repeating: "9", count: 79)],
                    ["1" + String(repeating: " ", count: 128)]] {
            XCTAssertThrowsError(try XauInviteQR.single(raw, for: .verification))
        }
    }

    func testNeverConfirmOnMismatchOrInAnUnavailableOrStaleView() throws {
        let code = try read(fixture)
        let active = try snapshot()
        XCTAssertFalse(active.verified)
        for other in ["123", fixture + "1", "simplex:/invitation#test"] {
            XCTAssertThrowsError(try code.request(.scanned(other), snapshot: active)) { error in
                XCTAssertEqual(error as? ContactVerification.Issue, .mismatch)
            }
        }
        XCTAssertEqual(try code.request(.compared, snapshot: active), ["op":"verify", "code":fixture])
        XCTAssertThrowsError(try code.request(.remove, snapshot: active))
        XCTAssertThrowsError(try code.request(.compared, snapshot: nil))
        XCTAssertThrowsError(try code.request(.compared, snapshot: snapshot(nil, phase: "blocked")))
        let marked = try snapshot(true)
        XCTAssertTrue(marked.verified)
        XCTAssertThrowsError(try code.request(.scanned(fixture), snapshot: marked))
        XCTAssertThrowsError(try code.request(.compared, snapshot: marked))
        XCTAssertEqual(try code.request(.remove, snapshot: marked), ["op":"unverify", "code":fixture])
        XCTAssertThrowsError(try snapshot(true, phase: "consent"))
        XCTAssertThrowsError(try snapshot(true, phase: "blocked"))
        XCTAssertFalse(marked.withoutMessages().verified)
        var protection = ConversationProtection(stamp: .init(id: UUID(), method: .separatePIN))
        protection.open(UUID(), snapshot: marked)
        let hidden = protection.receive(marked)
        XCTAssertFalse(hidden.verified)
        XCTAssertEqual(protection.content(hidden)?.verified, true)
        protection.close()
        XCTAssertNil(protection.content(hidden))
    }

    @MainActor func testIncomingPollSupersedesFirstReadButDoesNotRepeatTheWrite() async throws {
        for initial in [false, true] {
            let action: ContactVerification.Action = initial ? .remove : .compared
            var current = try snapshot(initial)
            var reads = 0
            try await ContactVerification.afterCommit(action, reload: {
                reads += 1
                if reads == 1 { return nil }
                current = try self.snapshot(!initial)
                return current
            }, current: { current })
            XCTAssertEqual(reads, 2)
            XCTAssertEqual(current.verified, !initial)

            // A newer refresh can also finish before the first one resumes.
            reads = 0
            try await ContactVerification.afterCommit(action, reload: {
                reads += 1
                return nil
            }, current: { current })
            XCTAssertEqual(reads, 1)
        }
    }

    @MainActor func testDoNotRetryAClosedSessionOrADefinitiveMismatch() async throws {
        let unchanged = try snapshot(false)
        for closed in [true, false] {
            var reads = 0
            do {
                try await ContactVerification.afterCommit(.compared, reload: {
                    reads += 1
                    return closed ? nil : unchanged
                }, current: { closed ? nil : unchanged })
                XCTFail("Unconfirmed mark")
            } catch {
                XCTAssertEqual(error as? ContactVerification.Issue, closed ? .closed : .unavailable)
            }
            XCTAssertEqual(reads, 1)
        }
    }

    func testReadRejectsMalformedOrIncompleteEngineOutput() {
        for value in ["", " 12", "1234 5", "123456", "12345  67", "12345 ", "12345\n67", "01234 5",
                      "12345 ٦", "12345 67\u{0}", String(repeating: "12345 ", count: 16)] {
            XCTAssertThrowsError(try read(value))
        }
        for size in [-1, 0, 2, Int64.max] as [Int64] {
            XCTAssertThrowsError(try ContactVerification(buffer: Data([49]), size: size))
        }
        XCTAssertThrowsError(try ContactVerification(buffer: Data([255]), size: 1))
    }
}
