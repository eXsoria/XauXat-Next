import XCTest
@testable import XauXatNext

final class ContactAliasTests: XCTestCase {
    private func view(_ alias: String? = nil, name: String = "Ana Maria", phase: String = "active",
                      hidden: Bool = false, deleted: Bool = false) throws -> PairedSnapshot {
        var wire: [String: Any] = ["name": deleted ? "" : name, "phase": phase, "link": "",
                                   "confirmation_pending": false, "rows": []]
        if let alias { wire["local_alias"] = alias }
        if phase == "blocked" || deleted { wire["revocation_pending"] = false }
        if hidden { wire["chat_deleted"] = true }
        if deleted { wire["contact_deleted"] = true }
        return try PairedSnapshot(data: JSONSerialization.data(withJSONObject: wire))
    }

    func testVisibleNameFollows370SearchAndKeepsTheActualProfileSeparate() throws {
        let legacy = try view()
        XCTAssertNil(legacy.localAlias)
        XCTAssertEqual(legacy.contactName, legacy.name)
        for contact in [try view("Família"), try view("Família", phase: "blocked"), try view("Família", hidden: true)] {
            XCTAssertEqual(contact.name, "Ana Maria")
            XCTAssertEqual(contact.localAlias, "Família")
            XCTAssertEqual(contact.contactName, "Família")
            XCTAssertEqual(contact.withoutMessages().contactName, contact.contactName)
            for contacts in [false, true] {
                XCTAssertTrue(contact.matchesContactName("FAM", contacts: contacts))
                XCTAssertTrue(contact.matchesContactName("", contacts: contacts))
                XCTAssertFalse(contact.matchesContactName("Ana", contacts: contacts))
                XCTAssertTrue(legacy.matchesContactName("ana", contacts: contacts))
            }
        }
        XCTAssertEqual(try view("Família", name: "Novo perfil").contactName, "Família")
        XCTAssertFalse(try view("Família", hidden: true).listedInChats(locked: false))
    }

    func testRenamingAProtectedChatKeepsMessagesAndDestructiveTokensOutOfPreviews() throws {
        let row: [String: Any] = ["id": Data(repeating: 1, count: 16).base64EncodedString(),
                                  "text": "histórico privado", "state": 0]
        func payload(_ alias: String) throws -> PairedSnapshot {
            let wire: [String: Any] = [
                "name": "Ana", "local_alias": alias, "phase": "active", "link": "", "rows": [row],
                "clear_token": Data(repeating: 2, count: 32).base64EncodedString(),
                "delete_token": Data(repeating: 3, count: 32).base64EncodedString(),
                "contact_token": Data(repeating: 4, count: 32).base64EncodedString()
            ]
            return try PairedSnapshot(data: JSONSerialization.data(withJSONObject: wire))
        }
        var state = ConversationProtection(stamp: .init(id: UUID(), method: .separatePIN))
        let first = try payload("A irmã")
        state.open(UUID(), snapshot: first)
        let list = state.receive(try payload("Ana local"))
        XCTAssertEqual(list.contactName, "Ana local")
        XCTAssertEqual(list.name, "Ana")
        XCTAssertTrue(list.rows.isEmpty)
        XCTAssertNil(list.clearToken)
        XCTAssertNil(list.deleteToken)
        XCTAssertNil(list.contactToken)
        XCTAssertFalse(list.matchesContactName("privado", contacts: false))
        XCTAssertEqual(state.content(list)?.rows.first?.text, "histórico privado")
        state.close()
        XCTAssertNil(state.content(list))
    }

    func testInvalidNamesAndPhasesNeverReachTheList() throws {
        for alias in ["", " nome", "nome ", "a\nb", "abc\u{202E}", String(repeating: "a", count: 1025)] {
            XCTAssertThrowsError(try view(alias))
        }
        for phase in ["consent", "joining", "invalidated"] {
            XCTAssertThrowsError(try view("privado", phase: phase))
        }
        XCTAssertThrowsError(try view("privado", phase: "invalidated", deleted: true))
        XCTAssertTrue(try view(phase: "invalidated", deleted: true).contactName.isEmpty)
    }

    func testTrimsOnlyOuterUnicodeWhitespaceAndLimitsActualBytes() throws {
        XCTAssertEqual(try ContactAlias.normalize("\u{2002} Ana  Maria\u{00A0}\u{3000}"), "Ana  Maria")
        XCTAssertEqual(try ContactAlias.normalize("\u{2002} \u{00A0}\u{3000}"), "")
        XCTAssertEqual(try ContactAlias.normalize("A 👩‍💻 B"), "A 👩‍💻 B")
        let exact = String(repeating: "🦊", count: 256)
        XCTAssertEqual(try ContactAlias.normalize(" \(exact)\u{3000}"), exact)
        XCTAssertThrowsError(try ContactAlias.normalize(exact + "x")) {
            XCTAssertEqual($0 as? ContactAlias.Issue, .size)
        }
        let denied = Array(0...31) + Array(127...159) + [0x061C, 0x200E, 0x200F] +
            Array(0x2028...0x202E) + Array(0x2066...0x2069)
        for point in denied {
            let scalar = try XCTUnwrap(UnicodeScalar(point))
            XCTAssertThrowsError(try ContactAlias.normalize("\(scalar)a"))
            XCTAssertThrowsError(try ContactAlias.normalize("b\(scalar)"))
            XCTAssertThrowsError(try ContactAlias.normalize("a\(scalar)b")) {
                XCTAssertEqual($0 as? ContactAlias.Issue, .characters)
            }
        }
    }

    func testSubmitAndFocusLossShareOneLocalWriteAndBlankRemovesTheAlias() throws {
        let session = ConversationBookmark()
        let original = try view()
        var editor = ContactAlias.Editor()
        XCTAssertEqual(editor.text(in: original, bookmark: session), "")
        editor.type("  A irmã  ", in: original, bookmark: session)
        let change = try XCTUnwrap(editor.begin(in: original, bookmark: session))
        XCTAssertTrue(editor.saving)
        XCTAssertNil(editor.begin(in: original, bookmark: session))
        XCTAssertEqual(change.command(in: original, session: session),
                       ["op": "local_alias", "expected": "", "alias": "A irmã"])
        editor.finish(change, failure: nil)
        let saved = try view("A irmã", name: "Ana atualizada")
        XCTAssertEqual(editor.text(in: saved, bookmark: session), "A irmã")
        editor.type(" A irmã ", in: saved, bookmark: session)
        XCTAssertNil(editor.begin(in: saved, bookmark: session))
        editor.type("   ", in: saved, bookmark: session)
        let clear = try XCTUnwrap(editor.begin(in: saved, bookmark: session))
        XCTAssertEqual(clear.command(in: saved, session: session),
                       ["op": "local_alias", "expected": "A irmã", "alias": ""])
        editor.finish(change, failure: .changed)
        XCTAssertTrue(editor.saving)
        editor.finish(clear, failure: nil)
        XCTAssertEqual(editor.text(in: original, bookmark: session), "")
    }

    func testStaleSelectionDifferentOwnerAndEquivalentUnicodeAreRechecked() throws {
        let owner = ConversationBookmark()
        let other = ConversationBookmark()
        var editor = ContactAlias.Editor()
        let saved = try view("Ana é")
        let decomposed = try view("Ana e\u{301}")
        editor.type("Lu", in: saved, bookmark: owner)
        XCTAssertEqual(editor.text(in: saved, bookmark: other), "Ana é")
        XCTAssertNil(editor.begin(in: saved, bookmark: other))
        editor.type("Lu", in: saved, bookmark: owner)
        XCTAssertNil(editor.begin(in: decomposed, bookmark: owner))
        XCTAssertEqual(editor.issue, .changed)
        editor.type("Ana e\u{301}", in: saved, bookmark: owner)
        let change = try XCTUnwrap(editor.begin(in: saved, bookmark: owner))
        XCTAssertNotNil(change.command(in: saved, session: owner))
        XCTAssertNil(change.command(in: saved, session: other))
        XCTAssertNil(change.command(in: nil, session: owner))
        XCTAssertNil(change.command(in: decomposed, session: owner))
        XCTAssertNil(change.command(in: try view(phase: "joining"), session: owner))
    }

    func testSwipeBeforeBlurPreparesOneWriteWithoutKeepingTheDraft() throws {
        let owner = ConversationBookmark()
        let saved = try view("Guardado")
        var editor = ContactAlias.Editor()
        editor.type(" Novo ", in: saved, bookmark: owner)
        let change = try XCTUnwrap(editor.dismiss(in: saved, bookmark: owner))
        XCTAssertEqual(change.command(in: saved, session: owner)?["alias"], "Novo")
        XCTAssertEqual(editor.text(in: saved, bookmark: owner), "Guardado")
        XCTAssertTrue(editor.saving)
        XCTAssertNil(editor.begin(in: saved, bookmark: owner))
        editor.finish(change, failure: nil)
        XCTAssertFalse(editor.saving)
        XCTAssertNil(editor.warning(in: owner))
        XCTAssertEqual(editor.text(in: try view("Novo"), bookmark: owner), "Novo")
    }

    func testStorageFailureAfterDismissalHasAWarningOnOnlyTheOriginalRoute() throws {
        let owner = ConversationBookmark()
        let saved = try view("Guardado")
        for blurFirst in [false, true] {
            var editor = ContactAlias.Editor()
            editor.type("Escrito", in: saved, bookmark: owner)
            let first = blurFirst ? editor.begin(in: saved, bookmark: owner) : nil
            let last = editor.dismiss(in: saved, bookmark: owner)
            XCTAssertNotEqual(first == nil, last == nil)
            let change = try XCTUnwrap(first ?? last)
            editor.finish(change, failure: .unavailable)
            XCTAssertEqual(editor.warning(in: owner), ContactAlias.Issue.unavailable.message)
            XCTAssertNil(editor.warning(in: ConversationBookmark()))
            XCTAssertEqual(editor.text(in: saved, bookmark: owner), "Guardado")
            XCTAssertNil(editor.begin(in: saved, bookmark: owner))
        }
    }

    func testInvalidDismissalWarnsWithoutWritingOrRetainingInput() throws {
        let owner = ConversationBookmark()
        let saved = try view()
        for (text, issue) in [("Inserido\n", ContactAlias.Issue.characters), (String(repeating: "A", count: 1025), .size)] {
            var editor = ContactAlias.Editor()
            editor.type(text, in: saved, bookmark: owner)
            XCTAssertNil(editor.dismiss(in: saved, bookmark: owner))
            XCTAssertFalse(editor.saving)
            XCTAssertEqual(editor.warning(in: owner), issue.message)
            XCTAssertNil(editor.warning(in: ConversationBookmark()))
            XCTAssertTrue(editor.text(in: saved, bookmark: owner).isEmpty)
            editor.type("Corrigido", in: saved, bookmark: owner)
            XCTAssertNil(editor.warning(in: owner))
            XCTAssertNotNil(editor.begin(in: saved, bookmark: owner))
        }
    }

    func testLosingAccessForgetsPendingFailuresAndPreventsDismissalWrites() throws {
        let owner = ConversationBookmark()
        let saved = try view()
        var editor = ContactAlias.Editor()
        editor.type("Alteração", in: saved, bookmark: owner)
        XCTAssertNil(editor.dismiss(in: nil, bookmark: owner))
        XCTAssertNil(editor.warning(in: owner))
        XCTAssertTrue(editor.text(in: saved, bookmark: owner).isEmpty)
        editor.type("Alteração", in: saved, bookmark: owner)
        let change = try XCTUnwrap(editor.begin(in: saved, bookmark: owner))
        XCTAssertNil(editor.dismiss(in: saved, bookmark: ConversationBookmark()))
        editor.finish(change, failure: .unavailable)
        XCTAssertNil(editor.warning(in: owner))
        XCTAssertFalse(editor.saving)
        XCTAssertTrue(editor.text(in: saved, bookmark: owner).isEmpty)
    }

    func testRefusedWriteKeepsTheDraftForRetryAndClosedViewDropsIt() throws {
        let owner = ConversationBookmark()
        let saved = try view("Local", phase: "blocked")
        var editor = ContactAlias.Editor()
        editor.type("a\u{0000}b", in: saved, bookmark: owner)
        XCTAssertNil(editor.begin(in: saved, bookmark: owner))
        XCTAssertEqual(editor.issue, .characters)
        editor.type("Nova", in: saved, bookmark: owner)
        let change = try XCTUnwrap(editor.begin(in: saved, bookmark: owner))
        editor.finish(change, failure: .unavailable)
        XCTAssertEqual(editor.text(in: saved, bookmark: owner), "Nova")
        XCTAssertEqual(editor.issue, .unavailable)
        let retry = try XCTUnwrap(editor.begin(in: saved, bookmark: owner))
        editor.finish(retry, failure: .closed)
        XCTAssertEqual(editor.text(in: saved, bookmark: owner), "Local")
        let permit = ContactAlias.Permit()
        XCTAssertNoThrow(try permit.check())
        permit.revoke()
        XCTAssertThrowsError(try permit.check())
    }
}
