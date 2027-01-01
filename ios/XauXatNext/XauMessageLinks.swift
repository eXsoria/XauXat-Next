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
    var allowsLinks = true
    /// Invisible trailing text that keeps room for overlaid metadata.
    var reserve = ""
    @Environment(\.xauOpenChatInvite) private var invite
    @Environment(\.openURL) private var browser
    @Environment(\.scenePhase) private var scene
    @State private var choice: URL?
    @State private var preview: XauWebPreview.Target?
    @State private var failed = false
    @State private var reveal = MessageFormatting.Reveal()

    private enum Action {
        case destination(MessageLinks.Target)
        case toggle(Int)
    }

    // Text receives short, opaque action URLs only. iOS never sees a tap
    // target containing an invitation or a site it could preview on its own.
    // Quoted previews share formatting but never carry interactive URLs.
    static func quotedText(_ text: String) -> AttributedString {
        Rendering(text, shown: [], allowsLinks: false, quoted: true).value
    }

    private struct Rendering {
        var value = AttributedString()
        var actions: [URL: Action] = [:]
        var hasSecrets = false

        init(_ text: String, shown: Set<Int>, allowsLinks: Bool, reserve: String = "") {
            self.init(text, shown: shown, allowsLinks: allowsLinks, quoted: false)
            guard !reserve.isEmpty else { return }
            var space = AttributedString(reserve)
            space.font = .caption
            space.foregroundColor = .clear
            value += space
        }

        init(_ text: String, shown: Set<Int>, allowsLinks: Bool, quoted: Bool) {
            let parts = MessageFormatting.parse(text, truncated: quoted)
            guard parts.count <= 512 else {
                value = AttributedString(MessageFormatting.preview(text, truncated: quoted))
                return
            }
            for (index, part) in parts.enumerated() {
                var span = AttributedString(part.text)
                switch part.style {
                case .plain:
                    if allowsLinks { appendLinks(part.text); continue }
                case .secret:
                    hasSecrets = true
                    if !shown.contains(index) { span = AttributedString(MessageFormatting.mask) }
                    if !quoted, let key = URL(string: "xau-message-action:/\(UUID().uuidString)") {
                        span.link = key
                        span.underlineStyle = .single
                        actions[key] = .toggle(index)
                    }
                case .bold: span.inlinePresentationIntent = .stronglyEmphasized
                case .italic: span.inlinePresentationIntent = .emphasized
                case .strike: span.strikethroughStyle = .single
                case .snippet: span.font = .body.monospaced()
                case .small: span.font = .footnote
                case .red: span.foregroundColor = .red
                case .green: span.foregroundColor = .green
                case .blue: span.foregroundColor = .blue
                case .yellow: span.foregroundColor = .yellow
                case .cyan: span.foregroundColor = .cyan
                case .magenta: span.foregroundColor = Color(uiColor: .magenta)
                }
                value += span
            }
        }

        private mutating func appendLinks(_ text: String) {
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
                    actions[key] = .destination(target)
                } else {
                    value += AttributedString(part.text)
                }
            }
        }
    }

    var body: some View {
        let content = Rendering(text, shown: scene == .active ? reveal.visible(in: text) : [],
                                allowsLinks: allowsLinks, reserve: reserve)
        if content.actions.isEmpty {
            Text(content.value)
        } else {
            Text(content.value)
                .accessibilityHint(content.hasSecrets ? "Toca nos pontos para mostrar ou ocultar o texto." : "")
                .environment(\.openURL, OpenURLAction { key in
                    guard scene == .active, let action = content.actions[key] else { return .discarded }
                    switch action {
                    case .destination(.invitation(let raw)): invite(raw)
                    case .destination(.web(let url)): choice = url
                    case .toggle(let index):
                        reveal.toggle(index, in: text)
                    }
                    return .handled
                })
                .alert("Ligação externa", isPresented: Binding(
                    get: { choice != nil }, set: { if !$0 { choice = nil } }
                ), presenting: choice) { url in
                    Button("Cancelar", role: .cancel) {}
                    if #available(iOS 17.0, *), let target = XauWebPreview.Target.candidate(in: text),
                       target.url == url {
                        Button("Pré-visualizar pelo Tor") {
                            guard scene == .active, allowsLinks, XauWebPreview.Target.candidate(in: text) == target
                            else { return }
                            preview = target
                        }
                    }
                    Button("Abrir no navegador") {
                        guard scene == .active, allowsLinks, content.actions.values.contains(where: {
                            if case .destination(.web(let value)) = $0 { return value == url }
                            return false
                        })
                        else { return }
                        browser(url) { opened in if !opened { failed = true } }
                    }
                } message: { url in
                    Text(verbatim: "\(url.absoluteString)\n\nAo abrir no navegador, sais do Tor do XauXat. O site pode ver o teu endereço IP.")
                }
                .sheet(item: $preview) { target in
                    if #available(iOS 17.0, *), scene == .active, allowsLinks,
                       XauWebPreview.Target.candidate(in: text) == target {
                        XauWebPreviewSheet(target: target)
                    }
                }
                .alert("Não foi possível abrir a ligação.", isPresented: $failed) {
                    Button("OK", role: .cancel) {}
                }
                .onChange(of: text) { _ in reset() }
                .onChange(of: scene) { if $0 != .active { reset() } }
                .onDisappear { reset() }
        }
    }

    private func reset() { choice = nil; preview = nil; reveal = MessageFormatting.Reveal() }
}
