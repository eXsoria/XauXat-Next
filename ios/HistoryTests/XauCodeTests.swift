import Foundation
import XCTest
#if DEBUG
import CryptoKit
import Security
#endif
@testable import XauXatNext

final class XauCodeTests: XCTestCase {
    // Independent v1 vectors generated with Node's standard crypto library.
    // Fixed inputs are for these synthetic messages only.
    private let knownText = #"{"kdf":"pbkdf2-sha256","kdfIterations":210000,"kind":"text","maxAttempts":3,"salt":"AQEBAQEBAQEBAQEBAQEBAQ==","sealedPayload":"AwMDAwMDAwMDAwMDTkLAnjiQHtRNCo71YtnhyFR5vKaIReRo4XGbcHnhK2fKjTt0VHPlJSMFPm0SD0Pjusrw0CeOK97zmsmguzfkUHJcPmhV","version":1}"#
    private let knownFile = #"{"destroyAfterMaxAttempts":true,"kdf":"pbkdf2-sha256","kdfIterations":210000,"kind":"file","maxAttempts":5,"salt":"AgICAgICAgICAgICAgICAg==","sealedPayload":"BAQEBAQEBAQEBAQEbbbl8k+R6k8+qrIhg9CMaH+Jypyh3KESfldN/glMamHxTnvwY1EAtMg68N8mpCX9gGNKo3DpCRmKV8PwYO1nUQ5KrPpqaaCF//BNAIrJbXPQWWUia/1AsAPTdKxNuY7cHB747ZQn4NkG/DYh","version":1}"#
    private let knownCode = "Xau-test-only-2026"

    func testKnownV1MarkersAndPersistedAttemptStates() throws {
        let text = Data(knownText.utf8)
        let wire = "🔒 XauXat protected content. Update XauXat to unlock it.\nxauxat-code-lock:v1:" +
            text.base64EncodedString()
        let envelope = try XauCodeEnvelope.fromWireText(wire)
        XCTAssertEqual(try envelope.encoded(), text)
        XCTAssertEqual(try envelope.wireText(), wire)
        XCTAssertEqual(envelope.maxAttempts, 3)
        XCTAssertFalse(envelope.destroyAfterMaxAttempts)
        let file = try XauCodeEnvelope.decode(Data(knownFile.utf8))
        XCTAssertEqual(try file.encoded(), Data(knownFile.utf8))
        XCTAssertTrue(file.destroyAfterMaxAttempts)
        XCTAssertThrowsError(try file.wireText())
        XCTAssertEqual(XauCodeEnvelope.fileKind(fromWireText: XauCodeEnvelope.fileWireText(kind: file.kind)), .file)
        XCTAssertThrowsError(try XauCodeEnvelope.fromWireText("prefix" + wire))
        XCTAssertThrowsError(try XauCodeEnvelope.decode(Data(knownText.replacingOccurrences(of: "210000", with: "1").utf8)))
        for destroy in [false, true] {
            var counter = XauCodeAttempts()
            XCTAssertEqual(try counter.reserve(limit: 2, destroy: destroy), .rejected(remaining: 1))
            counter = try JSONDecoder().decode(XauCodeAttempts.self, from: JSONEncoder().encode(counter))
            XCTAssertEqual(try counter.reserve(limit: 2, destroy: destroy), destroy ? .destroyed : .exhausted)
            let stored = try JSONEncoder().encode(counter)
            counter = try JSONDecoder().decode(XauCodeAttempts.self, from: stored)
            XCTAssertThrowsError(try counter.reserve(limit: 2, destroy: destroy))
        }
    }

    #if DEBUG
    func testSyntheticContentWithKnownCredentialAndLocalKeychain() async throws {
        let owner = UUID()
        let access = XauCodeAccess.shared
        let permit = ProfilePermit()
        let text = try XauCodeEnvelope.decode(Data(knownText.utf8))
        let file = try XauCodeEnvelope.decode(Data(knownFile.utf8))
        let altered = try XauCodeEnvelope.decode(Data(knownFile.replacingOccurrences(of: "Attempts\":5", with: "Attempts\":4").utf8))
        let last = try XauCodeEnvelope.seal(.init(text: "synthetic"), code: knownCode, maxAttempts: 1,
                                            destroyAfterMaxAttempts: true)
        defer { for value in [text, file, altered, last] { removeFixture(value, owner: owner) } }
        do {
            _ = try await access.unlock(text, code: "known-other-code", owner: owner, permit: permit)
            XCTFail("Unexpected success")
        } catch XauCodeError.denied(.rejected(remaining: 2)) {}
        let other = try await access.status(text, owner: UUID())
        XCTAssertEqual(other, .ready(remaining: 3))
        let decoded = try await access.unlock(text, code: knownCode, owner: owner, permit: permit)
        XCTAssertEqual(decoded.text, "known synthetic text")
        let cleared = try await access.status(text, owner: owner)
        XCTAssertEqual(cleared, .ready(remaining: 3))
        let bytes = try await access.unlock(file, code: knownCode, owner: owner, permit: permit)
        XCTAssertEqual(bytes.body, Data("123".utf8))
        XCTAssertEqual(bytes.fileName, "test.txt")
        do {
            _ = try await access.unlock(altered, code: knownCode, owner: owner, permit: permit)
            XCTFail("Changed attempt policy accepted")
        } catch XauCodeError.denied(.rejected(remaining: 3)) {}
        do {
            _ = try await access.unlock(last, code: "known-other-code", owner: owner, permit: permit)
            XCTFail("Unexpected success")
        } catch XauCodeError.denied(.destroyed) {}
        let persisted = try await access.status(XauCodeEnvelope.decode(last.encoded()), owner: owner)
        XCTAssertEqual(persisted, .destroyed)
        permit.revoke()
        do {
            _ = try await access.unlock(text, code: knownCode, owner: owner, permit: permit)
            XCTFail("Revoked presentation")
        } catch is CancellationError {}
    }

    private func removeFixture(_ value: XauCodeEnvelope, owner: UUID) {
        guard let encoded = try? value.encoded() else { return }
        let digest = SHA256.hash(data: Data(owner.uuidString.utf8) + encoded)
        let entry: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: Data(digest).base64EncodedString(),
            kSecAttrService as String: "pt.exsoria.xauxat.next.content-attempts.v1",
            kSecAttrSynchronizable as String: false
        ]
        SecItemDelete(entry as CFDictionary)
    }
    #endif
}
