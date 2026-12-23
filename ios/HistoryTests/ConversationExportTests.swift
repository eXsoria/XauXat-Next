import XCTest
@testable import XauXatNext

final class ConversationExportTests: XCTestCase {
    typealias Row = XauHistory.Message
    private let prefix = "🔒 XauXat protected content. Update XauXat to unlock it.\n"
    private let original = "  Olá 👋\nhttps://exemplo.invalid \n"

    private func row(_ value: String, _ state: XauHistory.State = .received, key: UInt8 = 8) -> Row {
        Row(id: Data(repeating: key, count: 16), text: value, state: state)
    }

    private func reply(to message: Row, version: Int?) -> Row {
        var response = row("Resposta", .delivered, key: 9)
        let link = ConversationQuote.Reference(id: message.id.base64EncodedString(),
                                               outgoing: message.rowID.outgoing, version: version)
        response.quote = ConversationQuote(link, earlier: [message.rowID: message])
        return response
    }

    func testOnlySelectedTextIncludingWhitespaceAndDirection() throws {
        var sent = row(original, .queued)
        let received = row("Outro texto")
        sent.createdAt = Date()
        sent.previous = ["Mais antigo"]
        let selection = try XCTUnwrap(ConversationExport(sent))
        XCTAssertEqual(selection.text(in: [received, sent]), original)
        XCTAssertNil(selection.text(in: [row(original)]))
        XCTAssertNil(selection.text(in: [row(original, .queued, key: 7)]))
        XCTAssertEqual(selection.text(in: [row(original, .read)]), original)
        XCTAssertNil(selection.text(in: []))
    }

    func testRefusesChangedBytesIncludingEquivalentUnicode() throws {
        let selection = try XCTUnwrap(ConversationExport(row("olá")))
        XCTAssertNil(selection.text(in: [row("ola\u{301}")]))
        XCTAssertNil(selection.text(in: [row("outro")]))
        XCTAssertNil(selection.text(in: [row("olá ")]))
        XCTAssertNil(ConversationExport(row("")))
    }

    func testForwardRequiresCurrentBodyAndAcceptedDirection() throws {
        let received = row(original)
        let sent = row(original, .accepted)
        let selection = try XCTUnwrap(ConversationExport(received))
        XCTAssertEqual(selection.forward(in: [sent, received]), [
            "op": "forward", "id": received.id.base64EncodedString(),
            "direction": "received", "expected": original
        ])
        XCTAssertNil(selection.forward(in: [sent]))
        XCTAssertNil(selection.forward(in: [row(original + " ")]))
        let own = try XCTUnwrap(ConversationExport(sent))
        XCTAssertEqual(own.forward(in: [sent])?["direction"], "sent")
        for state in [XauHistory.State.queued, .uncertain, .sending, .rejected] {
            XCTAssertNil(own.forward(in: [row(original, state)]))
        }
        var changed = sent
        changed.editPending = true
        XCTAssertNil(own.forward(in: [changed]))
        changed.editPending = false
        changed.markedDeleted = true
        XCTAssertNil(own.forward(in: [changed]))
        changed.markedDeleted = false
        changed.disconnected = true
        XCTAssertNil(own.forward(in: [changed]))
    }

    func testForwardRequiresSameOrdinaryAttachmentAndDirectionWithoutExportingIt() throws {
        func attachment(_ state: XauHistory.State = .received, name: String = "report.txt",
                        text: String = "caption ", ready: Bool = true, cancelled: Bool = false) -> Row {
            var message = row(text, state)
            message.attachment = ConversationAttachment(name: name, kind: "file", size: 12, ready: ready,
                                                       cancelled: cancelled, preview: nil)
            return message
        }
        let received = attachment()
        let sent = attachment(.delivered)
        let selection = try XCTUnwrap(ConversationExport(received, part: .attachment))
        let selected = try XCTUnwrap(selection.resolveForward(in: [sent, received]))
        XCTAssertEqual(selected.command, [
            "op": "forward_attachment", "id": received.id.base64EncodedString(),
            "direction": "received", "expected": "caption "
        ])
        XCTAssertTrue(selected.canDownload)
        XCTAssertNil(ConversationExport(received))
        XCTAssertNil(selection.text(in: [received]))
        let own = try XCTUnwrap(ConversationExport(sent, part: .attachment)?.resolveForward(in: [received, sent]))
        XCTAssertFalse(own.canDownload)
        XCTAssertEqual(own.command["direction"], "sent")
        for changed in [sent, row("caption "), attachment(text: "caption"), attachment(name: "other.txt"),
                        attachment(ready: false), attachment(cancelled: true)] {
            XCTAssertNil(selection.forward(in: [changed]))
        }
        var single = received
        single.attachment?.mode = "view_once"
        var partial = received
        partial.attachment?.open_count = 0
        var deleted = received
        deleted.markedDeleted = true
        var blocked = received
        blocked.disconnected = true
        for bad in [single, partial, deleted, blocked, attachment(.sending), attachment(name: "xauxat-voice-once-msg.m4a"),
                    attachment(text: prefix + "xauxat-code-lock-file:v1:file")] {
            XCTAssertNil(ConversationExport(bad, part: .attachment))
            XCTAssertNil(selection.forward(in: [bad]))
        }
    }

    func testForwardOfReplyNeverExportsQuoteOrPreviousBody() throws {
        var source = row("texto atual")
        source.previous = [original]
        let response = reply(to: source, version: 1)
        let rows = [source, response]
        XCTAssertNil(ConversationExport(response, part: .quote)?.forward(in: rows))
        XCTAssertNil(ConversationExport(source, part: .previous(0))?.forward(in: rows))
        XCTAssertEqual(ConversationExport(response)?.forward(in: rows), [
            "op": "forward", "direction": "sent", "id": response.id.base64EncodedString(),
            "expected": "Resposta"
        ])
    }

    func testVersionSelectionCannotMoveToAnotherBody() throws {
        var message = row("Atual")
        message.previous = ["Primeira", "Segunda"]
        let selection = try XCTUnwrap(ConversationExport(message, part: .previous(0)))
        XCTAssertEqual(selection.text(in: [message]), "Primeira")
        XCTAssertNil(ConversationExport(message, part: .previous(-1)))
        XCTAssertNil(ConversationExport(message, part: .previous(2)))
        message.previous.removeFirst()
        XCTAssertNil(selection.text(in: [message]))
        message.previous.removeAll()
        XCTAssertNil(selection.text(in: [message]))
    }

    func testQuoteMustResolveToSameTargetAndVersionInLiveHistory() throws {
        var source = row("Atual")
        source.previous = [original]
        let response = reply(to: source, version: 1)
        let quote = try XCTUnwrap(ConversationExport(response, part: .quote))
        XCTAssertEqual(quote.text(in: [source, response]), original)
        XCTAssertEqual(ConversationExport(response)?.text(in: [source, response]), "Resposta")
        XCTAssertNil(quote.text(in: [response]))
        XCTAssertNil(quote.text(in: [response, source]))
        XCTAssertNil(quote.text(in: [source, reply(to: source, version: 0)]))
        let other = row(original, key: 10)
        XCTAssertNil(quote.text(in: [source, other, reply(to: other, version: 0)]))
        XCTAssertNil(ConversationExport(reply(to: source, version: nil), part: .quote))
        source.previous = []
        XCTAssertNil(quote.text(in: [source, response]))
    }

    func testProtectedTextAndFilesNeverBecomeExportable() throws {
        for marker in ["xauxat-code-lock:v1:content", "xauxat-code-lock-file:v1:image"] {
            let protected = row(prefix + marker)
            XCTAssertNil(ConversationExport(protected))
            XCTAssertNil(ConversationExport(reply(to: protected, version: 0), part: .quote))
            var message = row(original)
            message.previous = [protected.text]
            XCTAssertNil(ConversationExport(message, part: .previous(0)))
            XCTAssertNil(ConversationExport(reply(to: message, version: 1), part: .quote))
            let selection = try XCTUnwrap(ConversationExport(message))
            XCTAssertNil(selection.text(in: [protected]))
        }
    }
}
