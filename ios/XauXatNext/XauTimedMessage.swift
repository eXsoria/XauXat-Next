// Visual reference: XauXat 0.0.1 (370) CIMetaView, ChatView.
// See ios/NOTICE.md. The open text belongs to this bubble alone.
import SwiftUI

struct XauTimedMessage: View {
    let row: XauHistory.Message
    let timer: ConversationTimed
    let viewport: Namespace.ID
    let height: CGFloat
    // nil until the hosting cell has a measured origin in the real viewport.
    var cellOrigin: CGFloat? = 0
    @Environment(\.messageActions) private var actions
    @Environment(\.scenePhase) private var scene
    @State private var mounted = false
    @State private var visibility = Visibility.outside
    @State private var exposure = ConversationTimed.Exposure()
    @State private var failed = false

    private enum Visibility: Int { case outside, partial, readable }

    private struct Position: PreferenceKey {
        static let defaultValue = Visibility.outside
        static func reduce(value: inout Visibility, nextValue: () -> Visibility) {
            value = nextValue()
        }
    }

    // A long body can be taller than its placeholder. Once opened, keep
    // it readable until it leaves the viewport instead of oscillating
    // between a small placeholder and a partially visible paragraph.
    private var enabled: Bool {
        mounted && scene == .active && actions?.openTimed != nil &&
        (visibility == .readable || (visibility == .partial && exposure.deadline != nil))
    }

    private var outgoing: Bool { row.rowID.outgoing }

    var body: some View {
        let deadline = exposure.deadline
        VStack(alignment: .trailing, spacing: 3) {
            if enabled, let text = exposure.text(for: timer) {
                XauMessageLinks(text: text, allowsLinks: false).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(verbatim: failed ? "Mensagem indisponível" : ConversationTimed.placeholder)
                    .italic().foregroundColor(.secondary)
            }
            metadata
        }
        .textSelection(.disabled)
        .privacySensitive()
        .modifier(ChatBubbleFace(outgoing: outgoing))
        .environment(\.xauBubbleSent, row.bubbleSent(outgoing: outgoing))
        .modifier(XauBubbleRow(outgoing: outgoing))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("message.timed")
        .background(GeometryReader { proxy in
            let frame = proxy.frame(in: .named(viewport))
            Color.clear.preference(key: Position.self, value: position(frame))
        })
        .onPreferenceChange(Position.self) { visibility = $0 }
        .onAppear { mounted = true }
        .onDisappear {
            mounted = false
            visibility = .outside
            hide()
        }
        .onChange(of: enabled) { if !$0 { hide() } }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            hide()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            if exposure.deadline != nil, exposure.text(for: timer) == nil { hide() }
        }
        .task(id: enabled) { @MainActor in
            guard enabled, let open = actions?.openTimed else { return }
            let permit = exposure.begin()
            if timer.expiresAt == nil {
                do { try await Task.sleep(nanoseconds: ConversationTimed.readDelay) }
                catch { return }
            }
            guard enabled, !Task.isCancelled, !permit.isCancelled else { return }
            let result = await open(row.rowID, permit)
            guard enabled, !Task.isCancelled, !permit.isCancelled else { return }
            exposure.finish(permit, result)
            failed = result == nil
        }
        .task(id: deadline) { @MainActor in
            guard let deadline else { return }
            do { try await ConversationTimed.wait(until: deadline) }
            catch { return }
            if exposure.deadline == deadline { hide() }
        }
    }

    private func position(_ local: CGRect) -> Visibility {
        guard let cellOrigin else { return .outside }
        let frame = local.offsetBy(dx: 0, dy: cellOrigin)
        guard height > 0, frame.height > 0, frame.maxY > 0, frame.minY < height else { return .outside }
        return ConversationTimed.visible(minY: frame.minY, maxY: frame.maxY, height: height) ? .readable : .partial
    }

    private func hide() {
        exposure.hide()
        failed = false
    }

    // Only the timer and status are part of the menu label. A system
    // contextual preview of the entire bubble could outlive its deadline.
    private var metadata: some View {
        Menu {
            Button { actions?.information(row.rowID) } label: {
                Label("Informação", systemImage: "info.circle")
            }
            .accessibilityIdentifier("message.timed.info")
            if let erase = actions?.erase, let selection = ConversationErasure(row) {
                Button(role: .destructive) { erase(selection) } label: {
                    Label("Apagar", systemImage: "trash")
                }
                .accessibilityIdentifier("message.erase")
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "timer")
                Text(verbatim: TimedUnit.duration(timer.ttl, compact: true))
                    .accessibilityLabel(Text(verbatim: TimedUnit.duration(timer.ttl)))
                if let created = row.createdAt { Text(created, style: .time) }
                // The same words as an ordinary sent bubble in this conversation.
                // A failed or uncertain one gets the same glyph too.
                if outgoing, let delivery = row.delivery {
                    Text(verbatim: delivery.text)
                    XauStatusMark(mark: delivery.mark)
                }
            }
            .font(.caption2)
            .foregroundColor(.secondary)
            .frame(minWidth: 44, minHeight: 24)
            .contentShape(Rectangle().inset(by: -10))
        }
        .accessibilityHint("Opções da mensagem temporária")
        .accessibilityIdentifier("message.timed.options")
    }
}
