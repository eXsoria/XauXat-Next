import Foundation
import XCTest
@testable import XauXatNext

final class WebPreviewTests: XCTestCase {
    let ordinary = "https://example.org/caminho"

    func testChoiceAndPayloadStayWithOneReplyAndExactDraft() throws {
        let session = NSObject()
        let other = NSObject()
        let scope = ObjectIdentifier(session)
        let route = UUID()
        let reply = UUID()
        let text = "Olha " + ordinary
        let selected = try XCTUnwrap(XauWebPreview.Selection(scope: scope, route: route, reply: reply, text: text))
        XCTAssertTrue(selected.current(scope: scope, route: route, reply: reply, text: text))
        XCTAssertFalse(selected.current(scope: ObjectIdentifier(other), route: route, reply: reply, text: text))
        XCTAssertFalse(selected.current(scope: scope, route: UUID(), reply: reply, text: text))
        XCTAssertFalse(selected.current(scope: scope, route: route, reply: nil, text: text))
        XCTAssertFalse(selected.current(scope: scope, route: route, reply: reply, text: text + "!"))

        let card = XauWebPreview(uri: ordinary, title: "Exemplo", description: "Descrição")
        let message = ["op": "enqueue", "text": text]
        let response = ["op": "reply", "text": text, "id": "test", "expected": "Antiga", "direction": "received"]
        for fields in [message, response] {
            let request = try XCTUnwrap(XauWebPreview.Command(fields, preview: card))
            let json = try JSONEncoder().encode(request)
            let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: json) as? [String: Any])
            XCTAssertEqual(object.count, fields.count + 1)
            for (key, value) in fields { XCTAssertEqual(object[key] as? String, value) }
            XCTAssertEqual((object["preview"] as? [String: String])?["uri"], ordinary)
        }
        for fields in [["op": "reply", "text": text], ["op": "edit", "text": text],
                       ["op": "timed", "text": text], ["op": "enqueue", "text": text + "/outro"]] {
            XCTAssertNil(XauWebPreview.Command(fields, preview: card))
        }
        let decoder = JSONDecoder()
        XCTAssertNil(try decoder.decode(XauWebPreview.Received.self, from: Data("[]".utf8)).value)
        XCTAssertEqual(try decoder.decode(XauWebPreview.Received.self, from: JSONEncoder().encode(card)).value, card)
    }

    func testEligibilityNeedsAnOrdinaryStandaloneHTTPSLink() throws {
        for raw in ["https://example.org:443", "https://user:pw@example.org", "https://example.org/?token=a",
                    "https://example.org/%2523", "https://example.org/#123", "https://127.0.0.1",
                    "https://0x7f000001", "https://[::1]", "https://relay.onion/a", "https://foo.local",
                    "http://example.org", "https://simplex.chat/invitation", "https://smp5.simplex.im/a#s",
                    "https://xauxat.app/group-access", "https://site.org/a#abc", "https://site.org/c",
                    "https://site.org/?xau_invite=secret", "simplex:/contact#/?q=t"] {
            XCTAssertNil(XauWebPreview.Target(raw), raw)
        }
        let target = try XCTUnwrap(XauWebPreview.Target.candidate(in: "Ver\n\(ordinary) hoje"))
        XCTAssertEqual(target.host, "example.org")
        XCTAssertEqual(target.id, ordinary)
        for text in ["\(ordinary) \(ordinary)", "#oculto \(ordinary) aqui#",
                     "\(ordinary) simplex:/contact#/?q=t", "a \(ordinary).",
                     "🔒 XauXat protected content. Update XauXat to unlock it.\nxauxat-code-lock:v1:\n\(ordinary)"] {
            XCTAssertNil(XauWebPreview.Target.candidate(in: text))
        }
    }

    func testTextOnlyMetadataKeepsTheChosenURLAndIgnoresImagesAndScripts() throws {
        let source = try XCTUnwrap(XauWebPreview.Target(ordinary))
        let page = """
        <head><script><title>ignorar</title></script><title>Alternativa</title>
        <meta content='Título &amp; texto' property="og:title">
        <meta name="description" content="Um teste">
        <meta property='og:image' content='https://example.org/privado'>
        <meta property='og:url' content='https://another.org/site'></head><title>errado</title>
        """
        let card = try XCTUnwrap(XauWebPreview.parse(Data(page.utf8), from: source))
        XCTAssertEqual(card.uri, ordinary)
        XCTAssertEqual(card.title, "Título & texto")
        XCTAssertEqual(card.description, "Um teste")
        XCTAssertTrue(card.matches("Ver " + ordinary))
        XCTAssertFalse(card.matches(ordinary + "/outro"))
        XCTAssertNil(XauWebPreview.parse(Data("<title>simplex:/contact#secret</title>".utf8), from: source))
        XCTAssertNil(XauWebPreview.parse(Data(count: XauWebPreview.maxBytes + 1), from: source))
        let unicode = "<title>" + String(repeating: "à", count: 300) + "</title>"
        let limited = try XCTUnwrap(XauWebPreview.parse(Data(unicode.utf8), from: source))
        XCTAssertEqual(limited.title.utf8.count, 256)
    }
}
