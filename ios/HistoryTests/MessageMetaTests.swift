import SwiftUI
import XCTest
@testable import XauXatNext

@MainActor
final class MessageMetaTests: XCTestCase {
    func testReceivedMessagesReserveBlankRoomForTheirMetadata() {
        let none = XauMessageMeta(status: nil, edited: false, time: nil)
        XCTAssertTrue(none.isEmpty)
        XCTAssertEqual(none.reserve, "")

        let received = XauMessageMeta(status: nil, edited: true, time: "09:41")
        XCTAssertFalse(received.isEmpty)
        // Nothing VoiceOver would read, and nothing a line break could trim.
        XCTAssertTrue(received.reserve.unicodeScalars.dropLast().allSatisfy { $0 == " " || $0 == "\u{2007}" })
        XCTAssertEqual(received.reserve.unicodeScalars.last, "\u{2060}")
        XCTAssertGreaterThan(received.reserve.count,
                             XauMessageMeta(status: nil, edited: false, time: "09:41").reserve.count)
    }

    func testSentBubblesUseTheStatusWordsAndMarksOfTheOriginal() {
        func meta(_ state: XauHistory.State) -> XauMessageMeta {
            XauMessageMeta(XauHistory.Message(id: Data(repeating: 1, count: 16), text: "A", state: state))
        }
        XCTAssertNil(meta(.received).status)
        XCTAssertNil(meta(.received).mark)
        XCTAssertEqual(meta(.queued).status, "Envio pendente")
        XCTAssertNil(meta(.queued).mark)
        XCTAssertEqual(meta(.sending).status, "A enviar para os relays")
        XCTAssertNil(meta(.sending).mark)
        XCTAssertEqual(meta(.rejected).status, "A entrega falhou")
        XCTAssertEqual(meta(.rejected).mark, .failed)
        // The original does not tell accepted, delivered and read apart.
        for state in [XauHistory.State.accepted, .delivered, .read] {
            XCTAssertEqual(meta(state).status, "Enviado")
            XCTAssertEqual(meta(state).mark, .sent)
        }
        // Unknown outcome is not reported as a retry or as a failure.
        XCTAssertEqual(meta(.uncertain).status, "Envio por confirmar")
        XCTAssertEqual(meta(.uncertain).mark, .warning)

        var editing = XauHistory.Message(id: Data(repeating: 1, count: 16), text: "A", state: .delivered)
        editing.editPending = true
        XCTAssertEqual(XauMessageMeta(editing).status, "A enviar edição…")
        XCTAssertNil(XauMessageMeta(editing).mark)
    }

    func testReservedRoomIsAtLeastAsWideAsTheVisibleMetadata() {
        func width<V: View>(_ view: V) -> CGFloat {
            UIHostingController(rootView: view.fixedSize()).sizeThatFits(in: CGSize(width: 2000, height: 2000)).width
        }
        for time in ["09:41", "11:58 PM", "23:59"] {
            let meta = XauMessageMeta(status: nil, edited: true, time: time)
            let plain = width(Text(verbatim: "Olá"))
            let reserved = width(Text(verbatim: "Olá") + Text(verbatim: meta.reserve).font(.caption))
            let shown = width(HStack(spacing: 4) {
                Image(systemName: "pencil")
                Text(verbatim: time)
            }.font(.caption))
            XCTAssertGreaterThan(shown, 20, time)
            XCTAssertGreaterThanOrEqual(reserved - plain, shown, time)
        }
    }

    // Renders the real bubble layout. The picture is evidence for review,
    // the assertions keep the geometry of the original.
    func testBubbleGeometryFollowsTheOriginal() throws {
        func bubble(_ text: String, _ meta: XauMessageMeta, outgoing: Bool) -> some View {
            XauBubbleContent(meta: meta, overlaid: !outgoing, sticker: false) {
                XauMessageLinks(text: text, allowsLinks: false, reserve: outgoing ? "" : meta.reserve)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .modifier(XauBubbleFrame(outgoing: outgoing, sticker: false, bottom: 5))
            .frame(maxWidth: 300, alignment: outgoing ? .trailing : .leading)
        }
        func size<V: View>(_ view: V) -> CGSize {
            UIHostingController(rootView: view.fixedSize()).sizeThatFits(in: CGSize(width: 2000, height: 2000))
        }
        let time = XauMessageMeta(status: nil, edited: false, time: "09:41")
        let sent = XauMessageMeta(status: "Enviado", edited: false, time: "09:41", mark: .sent)
        let line = size(Text(verbatim: "Olá")).height
        let caption = size(Text(verbatim: "09:41").font(.caption)).height

        // Received: 6 above the text, 6 below it; the time shares the line.
        XCTAssertEqual(size(bubble("Olá", time, outgoing: false)).height, 6 + line + 6, accuracy: 0.6)
        // Sent: 6 above, 2 between text and metadata, 5 below.
        XCTAssertEqual(size(bubble("Olá", sent, outgoing: true)).height, 6 + line + 2 + caption + 5, accuracy: 0.6)

        let long = "Chego por volta das sete, guarda-me um lugar perto da janela se conseguires."
        let sheet = VStack(spacing: 8) {
            bubble("Olá", time, outgoing: false).frame(maxWidth: .infinity, alignment: .leading)
            bubble(long, XauMessageMeta(status: nil, edited: true, time: "09:41"), outgoing: false)
                .frame(maxWidth: .infinity, alignment: .leading)
            bubble("Olá", sent, outgoing: true).frame(maxWidth: .infinity, alignment: .trailing)
            bubble(long, XauMessageMeta(status: "Enviado", edited: true, time: "09:42", mark: .sent), outgoing: true)
                .frame(maxWidth: .infinity, alignment: .trailing)
            bubble("Olá", XauMessageMeta(status: "Envio pendente", edited: false, time: "09:43"), outgoing: true)
                .frame(maxWidth: .infinity, alignment: .trailing)
            bubble("Olá", XauMessageMeta(status: "Envio por confirmar", edited: false, time: "09:43", mark: .warning),
                   outgoing: true)
                .frame(maxWidth: .infinity, alignment: .trailing)
            bubble("Olá", XauMessageMeta(status: "A entrega falhou", edited: false, time: "09:44", mark: .failed),
                   outgoing: true)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(16).frame(width: 393).background(Color(red: 0.95, green: 0.94, blue: 0.9))
        let renderer = ImageRenderer(content: sheet)
        renderer.scale = 3
        let image = try XCTUnwrap(renderer.uiImage)
        let picture = XCTAttachment(image: image)
        picture.name = "bubbles"
        picture.lifetime = .keepAlways
        add(picture)
    }
}
