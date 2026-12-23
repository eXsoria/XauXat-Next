import SwiftUI
import XCTest
@testable import XauXatNext

// Only test fixtures, rendered off the main app's navigation. These views
// have no PairedConversation, contact, device permissions or network access.
private struct EditorSample: View {
    @FocusState private var focused: Bool
    @State var draft: String
    var original: String?
    var reply: String?

    var body: some View {
        XauConversationComposer(draft: $draft, focus: $focused, canSend: !draft.isEmpty,
                                submit: { XCTFail("Unexpected submit") },
                                unavailable: { XCTFail("Unexpected menu action") }, original: original, reply: reply)
    }
}

private struct ComposerSample: View {
    let draft: String
    let scheme: ColorScheme

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            Text("Olá")
                .modifier(ChatBubbleStyle(outgoing: false, unavailable: {}))
                .padding(.horizontal, 16)
            Text("Até já")
                .modifier(ChatBubbleStyle(outgoing: true, unavailable: {}))
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            EditorSample(draft: draft)
        }
        .background(ConversationWallpaper(scheme: scheme))
        .environment(\.colorScheme, scheme)
        .ignoresSafeArea()
    }
}

private struct TimedBubbleSample: View {
    let row: XauHistory.Message
    let timer: ConversationTimed
    @Namespace private var viewport

    var body: some View {
        XauTimedMessage(row: row, timer: timer, viewport: viewport, height: 640)
            .padding(.horizontal, 16)
            .coordinateSpace(name: viewport)
    }
}

final class ConversationComposerTests: XCTestCase {
    private let paragraphs = String(repeating: "Olá 👋\nLinha seguinte\n\n", count: 15)

    @MainActor
    func testTimedBubbleAndDurationPickerFitACompactConversation() async throws {
        if #available(iOS 16, *) {
            let size = CGSize(width: 320, height: 640)
            let timer = try JSONDecoder().decode(ConversationTimed.self, from: Data(
                #"{"ttl":121,"expires_at":1800000030}"#.utf8))
            for category in [ContentSizeCategory.large, .accessibilityLarge] {
                for state in [XauHistory.State.received, .delivered] {
                    let row = XauHistory.Message(id: Data(repeating: 3, count: 16),
                                                 text: ConversationTimed.placeholder, state: state,
                                                 createdAt: Date(timeIntervalSince1970: 1_800_000_000), timed: timer)
                    let sample = TimedBubbleSample(row: row, timer: timer)
                        .environment(\.sizeCategory, category)
                    let fit = UIHostingController(rootView: sample).sizeThatFits(in: size)
                    XCTAssertGreaterThan(fit.height, 40)
                    XCTAssertLessThanOrEqual(fit.height, size.height + 1)
                    XCTAssertLessThanOrEqual(fit.width, size.width + 1)
                }
                let picker = XauTimedPicker(seconds: 121, enabled: true) { _ in XCTFail("Unexpected send") }
                    .environment(\.sizeCategory, category)
                let fit = UIHostingController(rootView: picker).sizeThatFits(in: size)
                XCTAssertGreaterThan(fit.height, 40)
                XCTAssertLessThanOrEqual(fit.width, size.width + 1)
            }
        }
    }

    @MainActor
    func testSixReactionsAndPendingStatusFitCompactBubbles() async {
        if #available(iOS 16, *) {
            let size = CGSize(width: 320, height: 640)
            let entries = ConversationReactions.Emoji.allCases.prefix(6).enumerated().map { index, icon in
                ConversationReactions.Wire(emoji: icon.glyph, mine: index < 3, peer: index >= 3)
            }
            let reactions = ConversationReactions(entries, enabled: true, pending: true)
            XCTAssertEqual(reactions.entries.count, 6)
            for outgoing in [true, false] {
                let message = XauHistory.Message(id: Data(repeating: 3, count: 16), text: "Olá",
                                                 state: outgoing ? .delivered : .received, reactions: reactions)
                for category in [ContentSizeCategory.large, .accessibilityLarge] {
                    let sample = Text(verbatim: message.text)
                        .modifier(ChatBubbleStyle(outgoing: outgoing, unavailable: {}, rowID: message.rowID,
                                                  selection: ConversationReactions.Selection(message)))
                        .padding(.horizontal, 16)
                        .environment(\.sizeCategory, category)
                    let fit = UIHostingController(rootView: sample).sizeThatFits(in: size)
                    XCTAssertGreaterThan(fit.height, 60)
                    XCTAssertLessThanOrEqual(fit.height, size.height + 1)
                    XCTAssertLessThanOrEqual(fit.width, size.width + 1)
                }
            }
        }
    }

    @MainActor
    func testReplyContextAndQuoteFitACompactConversation() async {
        if #available(iOS 16, *) {
            let size = CGSize(width: 320, height: 330)
            let message = XauHistory.Message(id: Data(repeating: 3, count: 16),
                                             text: paragraphs, state: .delivered)
            let reference = ConversationQuote.Reference(id: message.id.base64EncodedString(),
                                                        outgoing: true, version: 0)
            let quote = ConversationQuote(reference, earlier: [message.rowID: message])
            let sample = VStack(spacing: 0) {
                XauQuotedText(quote: quote, open: { _ in XCTFail("Unexpected jump") })
                EditorSample(draft: "Rascunho", reply: message.displayText)
            }
            let fit = UIHostingController(rootView: sample).sizeThatFits(in: size)
            XCTAssertGreaterThan(fit.height, 130)
            XCTAssertLessThanOrEqual(fit.height, size.height + 1)
            XCTAssertLessThanOrEqual(fit.width, size.width + 1)
        }
    }

    @MainActor
    func testEditingShowsContextWithAnEmptyOrLongReplacement() async {
        if #available(iOS 16, *) {
            let size = CGSize(width: 320, height: 550)
            for draft in ["", paragraphs] {
                let sample = EditorSample(draft: draft, original: "Mensagem anterior")
                let editor = UIHostingController(rootView: sample)
                let fit = editor.sizeThatFits(in: size)
                XCTAssertGreaterThan(fit.height, 94)
                XCTAssertLessThanOrEqual(fit.height, size.height + 1)
                XCTAssertLessThanOrEqual(fit.width, size.width + 1)
            }
        }
    }

    @MainActor
    func testCompactMultilineEditorGrowsWithinCap() async {
        if #available(iOS 16, *) {
            let size = CGSize(width: 320, height: 640)
            let short = UIHostingController(rootView: EditorSample(draft: "Olá")).sizeThatFits(in: size)
            let long = UIHostingController(rootView: EditorSample(draft: paragraphs)).sizeThatFits(in: size)
            XCTAssertLessThanOrEqual(long.width, size.width + 1)
            XCTAssertGreaterThan(long.height, short.height)
            XCTAssertGreaterThan(long.height, 100)
            XCTAssertLessThanOrEqual(long.height, 360 + 8 + 1)
        }
    }

    @MainActor
    func testMultilineEditorFitsAboveKeyboardWithLargeType() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true }
        let size = CGSize(width: 320, height: 220)
        let host = UIHostingController(rootView: EditorSample(draft: paragraphs)
            .environment(\.sizeCategory, .accessibilityLarge)
            .ignoresSafeArea())
        if #available(iOS 16, *) {
            let fit = host.sizeThatFits(in: size)
            XCTAssertLessThanOrEqual(fit.width, size.width + 1)
            XCTAssertGreaterThan(fit.height, 100)
            XCTAssertLessThanOrEqual(fit.height, size.height + 1)
        }
        window.rootViewController = host
        window.isHidden = false
        window.frame = CGRect(origin: .zero, size: size)
        window.layoutIfNeeded()
        await Task.yield()
        let image = UIGraphicsImageRenderer(size: size).image { _ in
            window.drawHierarchy(in: CGRect(origin: .zero, size: size), afterScreenUpdates: true)
        }
        let shot = XCTAttachment(image: image)
        shot.name = "Conversation-keyboard-large-text"
        shot.lifetime = .keepAlways
        add(shot)
    }

    @MainActor
    func testCompactEmptyAndFilledComposer() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true }
        for (scheme, draft, width) in [(ColorScheme.light, "", CGFloat(375)), (.dark, "Bom dia", CGFloat(320)),
                                       (.light, paragraphs, CGFloat(320))] {
            let host = UIHostingController(rootView: ComposerSample(draft: draft, scheme: scheme))
            let size = CGSize(width: width, height: draft == paragraphs ? 500 : 236)
            if #available(iOS 16, *) {
                let fit = host.sizeThatFits(in: size)
                XCTAssertLessThanOrEqual(fit.width, width + 1)
                XCTAssertLessThanOrEqual(fit.height, size.height + 1)
            }
            window.rootViewController = host
            window.isHidden = false
            window.frame = CGRect(origin: .zero, size: size)
            window.layoutIfNeeded()
            await Task.yield()
            let image = UIGraphicsImageRenderer(size: size).image { _ in
                window.drawHierarchy(in: CGRect(origin: .zero, size: size), afterScreenUpdates: true)
            }
            let shot = XCTAttachment(image: image)
            shot.name = draft.isEmpty ? "Conversation-empty" : "Conversation-typing"
            if draft == paragraphs { shot.name = "Conversation-multiline" }
            shot.lifetime = .keepAlways
            add(shot)
        }
    }
}
