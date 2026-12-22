import SwiftUI
import XCTest
@testable import XauXatNext

// Only test fixtures, rendered off the main app's navigation. These views
// have no PairedConversation, contact, device permissions or network access.
private struct ComposerSample: View {
    @FocusState private var focused: Bool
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
            XauConversationComposer(draft: .constant(draft), focus: $focused, canSend: !draft.isEmpty,
                                    submit: { XCTFail("Unexpected submit") },
                                    unavailable: { XCTFail("Unexpected menu action") })
        }
        .background(ConversationWallpaper(scheme: scheme))
        .environment(\.colorScheme, scheme)
        .ignoresSafeArea()
    }
}

final class ConversationComposerTests: XCTestCase {
    @MainActor
    func testCompactEmptyAndFilledComposer() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true }
        for (scheme, draft, width) in [(ColorScheme.light, "", CGFloat(375)), (.dark, "Bom dia", CGFloat(320))] {
            let host = UIHostingController(rootView: ComposerSample(draft: draft, scheme: scheme))
            let size = CGSize(width: width, height: 236)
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
            shot.lifetime = .keepAlways
            add(shot)
        }
    }
}
