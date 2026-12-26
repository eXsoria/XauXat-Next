// Appearance and contextual actions from XauXat 0.0.1 (370).
// See ios/NOTICE.md for provenance. Only this visible view owns the text.
import SwiftUI

struct XauMarkedMessage: View {
    struct Action {
        let open: Bool
        let enabled: Bool
        let toggle: () -> Void
    }

    let row: XauHistory.Message
    let unavailable: () -> Void
    @Environment(\.messageActions) private var actions
    @Environment(\.scenePhase) private var scene
    @State private var visible = false
    @State private var exposure = ConversationReveal()

    private var enabled: Bool { visible && scene == .active && actions?.reveal != nil }
    private var open: Bool { exposure.loading != nil || exposure.text != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                if open { Image(systemName: "trash") }
                Text(verbatim: row.status).italic()
                if let created = row.createdAt {
                    Text(created, style: .time).monospacedDigit()
                }
            }
            .font(.caption)
            .foregroundColor(.secondary)
            if enabled, let text = exposure.text {
                XauMessageLinks(text: text, allowsLinks: false).fixedSize(horizontal: false, vertical: true)
            }
        }
        .textSelection(.disabled)
        .privacySensitive()
        .modifier(ChatBubbleStyle(outgoing: row.rowID.outgoing, unavailable: unavailable, rowID: row.rowID,
                                  erasure: ConversationErasure(row),
                                  marked: Action(open: open, enabled: enabled, toggle: toggle)))
        .environment(\.xauBubbleSent, row.bubbleSent(outgoing: row.rowID.outgoing))
        .onAppear { visible = true }
        .onDisappear {
            visible = false
            exposure.hide()
        }
        .onChange(of: enabled) { if !$0 { exposure.hide() } }
        .task(id: exposure.loading) { @MainActor in
            guard let token = exposure.loading, enabled, let reveal = actions?.reveal else { return }
            let value = await reveal(row.rowID)
            guard !Task.isCancelled, enabled else { return }
            exposure.finish(token, value: value)
        }
    }

    private func toggle() {
        if open { exposure.hide() }
        else if enabled { _ = exposure.begin() }
    }
}
