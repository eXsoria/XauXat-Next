// Inline links follow MsgContentView from XauXat 370. See ios/NOTICE.md.
import SwiftUI

private struct XauOpenChatInviteKey: EnvironmentKey {
    static let defaultValue: (String) -> Void = { _ in }
}

extension EnvironmentValues {
    var xauOpenChatInvite: (String) -> Void {
        get { self[XauOpenChatInviteKey.self] }
        set { self[XauOpenChatInviteKey.self] = newValue }
    }
}

struct XauMessageLinks: View {
    let text: String
    @Environment(\.xauOpenChatInvite) private var invite
    @Environment(\.openURL) private var browser
    @Environment(\.scenePhase) private var scene
    @State private var choice: URL?
    @State private var failed = false

    // Text receives short, opaque action URLs only. iOS never sees a tap
    // target containing an invitation or a site it could preview on its own.
    private struct Rendering {
        var value = AttributedString()
        var actions: [URL: MessageLinks.Target] = [:]

        init(_ text: String) {
            for part in MessageLinks.parse(text) {
                if let target = part.target,
                   let key = URL(string: "xau-message-action:/\(UUID().uuidString)") {
                    var fragment: AttributedString
                    switch target {
                    case .invitation: fragment = AttributedString("Convite de contacto")
                    case .web: fragment = AttributedString(part.text)
                    }
                    fragment.link = key
                    fragment.underlineStyle = .single
                    value += fragment
                    actions[key] = target
                } else {
                    value += AttributedString(part.text)
                }
            }
        }
    }

    var body: some View {
        let content = Rendering(text)
        if content.actions.isEmpty {
            Text(verbatim: text)
        } else {
            Text(content.value)
                .environment(\.openURL, OpenURLAction { key in
                    guard scene == .active, let action = content.actions[key] else { return .discarded }
                    switch action {
                    case .invitation(let raw): invite(raw)
                    case .web(let url): choice = url
                    }
                    return .handled
                })
                .alert("Abrir ligação fora do XauXat?", isPresented: Binding(
                    get: { choice != nil }, set: { if !$0 { choice = nil } }
                ), presenting: choice) { url in
                    Button("Cancelar", role: .cancel) {}
                    Button("Abrir") {
                        guard scene == .active, MessageLinks.parse(text).contains(where: { $0.target == .web(url) })
                        else { return }
                        browser(url) { opened in if !opened { failed = true } }
                    }
                } message: { url in
                    Text(verbatim: "\(url.absoluteString)\n\nEsta ligação não usa o Tor do XauXat. O site pode ver o teu endereço IP.")
                }
                .alert("Não foi possível abrir a ligação.", isPresented: $failed) {
                    Button("OK", role: .cancel) {}
                }
                .onChange(of: text) { _ in choice = nil }
                .onChange(of: scene) { if $0 != .active { choice = nil } }
        }
    }
}
