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

    func testSentBubblesUseTheStatusWordsOfTheOriginalAndNoCheckMarkByProductDecision() {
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
        // Product decision, not what the reference code draws: no check
        // mark; accepted, delivered and read all read «Enviado».
        for state in [XauHistory.State.accepted, .delivered, .read] {
            XCTAssertEqual(meta(state).status, "Enviado")
            XCTAssertNil(meta(state).mark)
        }
        // Unknown outcome is not reported as a retry or as a failure.
        XCTAssertEqual(meta(.uncertain).status, "Envio por confirmar")
        XCTAssertEqual(meta(.uncertain).mark, .warning)

        var editing = XauHistory.Message(id: Data(repeating: 1, count: 16), text: "A", state: .delivered)
        editing.editPending = true
        XCTAssertEqual(XauMessageMeta(editing).status, "A enviar edição…")
        XCTAssertNil(XauMessageMeta(editing).mark)

        // Changes still in flight keep their own words, whatever the state.
        var marked = XauHistory.Message(id: Data(repeating: 1, count: 16), text: "A", state: .rejected)
        marked.markedDeleted = true
        XCTAssertEqual(XauMessageMeta(marked).status, "Marcada como eliminada")
        XCTAssertNil(XauMessageMeta(marked).mark)
        marked.deletePending = true
        XCTAssertEqual(XauMessageMeta(marked).status, "A enviar marcação…")
        var finishing = XauHistory.Message(id: Data(repeating: 1, count: 16), text: "A", state: .delivered)
        finishing.liveFinishing = true
        XCTAssertEqual(XauMessageMeta(finishing).status, "A concluir…")
        XCTAssertNil(XauMessageMeta(finishing).mark)
    }

    func testReservedRoomIsAtLeastAsWideAsTheVisibleMetadata() {
        var category = ContentSizeCategory.large
        func width<V: View>(_ view: V) -> CGFloat {
            UIHostingController(rootView: view.fixedSize().environment(\.sizeCategory, category))
                .sizeThatFits(in: CGSize(width: 4000, height: 4000)).width
        }
        var widths: [ContentSizeCategory: CGFloat] = [:]
        defer {
            // Without this the loop could pass twice at the same size, if
            // the category never reached the detached hosting controller.
            XCTAssertGreaterThan(widths[.accessibilityExtraExtraExtraLarge] ?? 0, widths[.large] ?? .infinity,
                                 "the larger category measures wider")
        }
        for size in [ContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
          category = size
          widths[size] = width(Text(verbatim: "09:41").font(.caption))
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
        let sent = XauMessageMeta(status: "Enviado", edited: false, time: "09:41")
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
            bubble(long, XauMessageMeta(status: "Enviado", edited: true, time: "09:42"), outgoing: true)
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

    func testSequenceInLightAndDarkAtPhoneWidths() throws {
        func sample(_ text: String, sent: Bool = false, last: Bool = true) -> some View {
            let meta = XauMessageMeta(status: sent ? "Enviado" : nil, edited: false, time: "09:41")
            let emoji = XauEmojiText(text)
            return XauReplyGesture(outgoing: sent, reply: {}) {
                XauBubbleContent(meta: meta, overlaid: !sent, sticker: false, emoji: emoji) {
                    XauMessageLinks(text: text, allowsLinks: false, reserve: sent ? "" : meta.reserve)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .modifier(XauBubbleFrame(outgoing: sent, sticker: false, bottom: 5, bareEmoji: !sent && emoji != nil))
            } reactions: { EmptyView() }
            .modifier(XauBubbleRow(outgoing: sent))
            .environment(\.xauBubbleTail, last)
            .padding(.bottom, XauMessageGrouping.gap(closes: last))
        }
        for width: CGFloat in [320, 390] {
            for mode in [ColorScheme.light, .dark] {
                let conversation = VStack(spacing: 0) {
                    sample("Bom dia!", last: false)
                    sample("O café junto à estação abre às dez. Encontramo-nos lá?")
                    sample("Sim, levo os bilhetes.", sent: true, last: false)
                    sample("Até já!", sent: true)
                    sample("🙌")
                    sample("☕️", sent: true)
                }
                .environment(\.xauBubbleWidth, XauMessageGrouping.width(in: width))
                .padding(16).frame(width: width)
                .background(ConversationWallpaper(scheme: mode))
                .environment(\.colorScheme, mode)
                let renderer = ImageRenderer(content: conversation)
                renderer.scale = 2
                let image = try XCTUnwrap(renderer.uiImage)
                XCTAssertEqual(image.size.width, width, accuracy: 1)
                XCTAssertGreaterThan(image.size.height, 250)
                let attachment = XCTAttachment(image: image)
                attachment.name = "chat-\(Int(width))-\(mode == .dark ? "dark" : "light")"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
    }

    // The decision the conversation view takes for every bubble.
    func testMetadataOnlyOverlaysPlainReceivedTextThatReadsLeftToRight() {
        func overlays(received: Bool = true, sticker: Bool = false, empty: Bool = false,
                      text: String? = "Olá", card: Bool = false) -> Bool {
            XauMessageMeta.overlays(received: received, sticker: sticker, empty: empty, text: text, card: card)
        }
        XCTAssertTrue(overlays())
        XCTAssertFalse(overlays(received: false), "sent keeps its own line")
        XCTAssertFalse(overlays(sticker: true))
        XCTAssertFalse(overlays(empty: true))
        XCTAssertFalse(overlays(text: nil), "a file or a code button, no text")
        XCTAssertFalse(overlays(card: true), "a link preview card ends the bubble")
        // Arabic and Hebrew end their last line on the left, under the room
        // that would be reserved, while the metadata stays on the right.
        XCTAssertFalse(overlays(text: "مرحبا"))
        XCTAssertFalse(overlays(text: "שלום"))
        XCTAssertFalse(overlays(text: "123 مرحبا"), "digits are not strong")
        XCTAssertTrue(overlays(text: "Olá مرحبا"), "the first strong character decides")
        XCTAssertTrue(overlays(text: "123"))
        // The reserved room sits on the last paragraph: that one decides.
        XCTAssertFalse(overlays(text: "Hello\nمرحبا"))
        XCTAssertTrue(overlays(text: "مرحبا\nHello"))
        XCTAssertFalse(overlays(text: "Hello\nمرحبا\n"), "a trailing line break changes nothing")
    }
}
