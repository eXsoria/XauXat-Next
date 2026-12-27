// Menu order and actions from ChatView and ChatItemInfoView (370).
// The data provider and clipboard policy belong to Next. See ios/NOTICE.md.
import SwiftUI
import UniformTypeIdentifiers

private enum ExportAction { case share, copy }

private struct MessageExportKey: EnvironmentKey {
    static let defaultValue: ((ConversationExport, ExportAction) -> Void)? = nil
}

private extension EnvironmentValues {
    var exportMessage: ((ConversationExport, ExportAction) -> Void)? {
        get { self[MessageExportKey.self] }
        set { self[MessageExportKey.self] = newValue }
    }
}

struct XauExportActions: View {
    let selection: ConversationExport?
    enum Entry { case share, copy }
    /// One of the two entries, for a menu that places them itself.
    var only: Entry?
    @Environment(\.exportMessage) private var perform

    var body: some View {
        if let selection, let perform {
            if only != .copy {
                Button { perform(selection, .share) } label: {
                    Label("Partilhar", systemImage: "square.and.arrow.up")
                }
                .accessibilityIdentifier("message.share")
            }
            if only != .share {
                Button { perform(selection, .copy) } label: {
                    Label("Copiar", systemImage: "doc.on.doc")
                }
                .accessibilityIdentifier("message.copy")
            }
        }
    }
}

@MainActor
final class MessageShare: Identifiable {
    let id = UUID()
    private var resolve: (() -> String?)?

    init(resolve: @escaping () -> String?) { self.resolve = resolve }

    var available: Bool { resolve?() != nil }
    func cancel() { resolve = nil }

    func copy(now: Date = Date(), write: ([[String: Any]], [UIPasteboard.OptionsKey: Any]) -> Void) {
        guard let text = resolve?() else { return }
        write([[UTType.utf8PlainText.identifier: text]],
              [.localOnly: true, .expirationDate: now.addingTimeInterval(300)])
    }

    // The provider outlives the menu. It receives no contact metadata or
    // temporary file. Revalidate on the main actor when iOS asks for bytes.
    func provider() -> NSItemProvider {
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: UTType.utf8PlainText.identifier,
                                            visibility: .all) { [weak self] complete in
            Task { @MainActor in
                guard let text = self?.resolve?() else {
                    self?.cancel()
                    complete(nil, CocoaError(.userCancelled))
                    return
                }
                complete(Data(text.utf8), nil)
            }
            return nil
        }
        return provider
    }

    func controller() -> UIActivityViewController {
        let configuration = UIActivityItemsConfiguration(itemProviders: [provider()])
        let activity = UIActivityViewController(activityItemsConfiguration: configuration)
        // The system copy action would bypass the local clipboard policy.
        activity.excludedActivityTypes = [.copyToPasteboard]
        activity.completionWithItemsHandler = { [weak self] _, _, _, _ in
            Task { @MainActor in self?.cancel() }
        }
        return activity
    }
}

struct MessageShareSheet: UIViewControllerRepresentable {
    let request: MessageShare
    func makeUIViewController(context: Context) -> UIActivityViewController { request.controller() }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct MessageExportHost: ViewModifier {
    @ObservedObject var chat: PairedConversation
    @Binding var sharing: MessageShare?
    let enabled: Bool
    @Environment(\.scenePhase) private var scene
    @State private var visible = false
    @State private var presentation = UUID()

    func body(content: Content) -> some View {
        let session = chat.bookmark
        let current = presentation
        return content
            .environment(\.exportMessage, { selection, action in
                guard visible, enabled, current == presentation,
                      scene == .active, sharing == nil else { return }
                let request = MessageShare { [weak chat, weak session] in
                    guard let session else { return nil }
                    return chat?.exportText(selection, in: session)
                }
                switch action {
                case .copy:
                    request.copy { UIPasteboard.general.setItems($0, options: $1) }
                case .share:
                    guard request.available else { return }
                    sharing = request
                }
            })
            .sheet(item: Binding(get: { sharing }, set: { if $0 == nil { cancel() } })) { request in
                MessageShareSheet(request: request).privacySensitive()
            }
            .onAppear { visible = true }
            .onDisappear {
                visible = false
                cancel()
            }
            .onChange(of: scene) { if $0 != .active { cancel() } }
            .onChange(of: enabled) { if !$0 { cancel() } }
            .onChange(of: ObjectIdentifier(session)) { _ in cancel() }
            .onChange(of: sharing?.available) { if $0 == false { cancel() } }
    }

    private func cancel() {
        presentation = UUID()
        sharing?.cancel()
        sharing = nil
    }
}
