// Adaptado do XauXat 141caa446, XauXatHomeView.swift. Ver ios/NOTICE.md.
// Os gestos e a seleção usam apenas as conversas presentes no motor Next.
// Interface de eXsoria/XauXat 8d263036, XauXatHomeView.swift (AGPL-3.0-only).
import SwiftUI

private struct XauRowRevealedKey: EnvironmentKey {
    static let defaultValue = false
}

private struct XauSwipingRowKey: EnvironmentKey {
    static let defaultValue: Binding<UUID?> = .constant(nil)
}

extension EnvironmentValues {
    var xauRowRevealed: Bool {
        get { self[XauRowRevealedKey.self] }
        set { self[XauRowRevealedKey.self] = newValue }
    }
    var xauSwipingRow: Binding<UUID?> {
        get { self[XauSwipingRowKey.self] }
        set { self[XauSwipingRowKey.self] = newValue }
    }
}

/// Search observes the list without taking over a row's horizontal gesture.
struct XauSearchPull: ViewModifier {
    @Binding var searching: Bool
    let query: String
    var enabled = true
    @State private var activeRow: UUID?

    nonisolated static func changesSearch(distance: CGFloat, visible: Bool, swiping: Bool, query: String) -> Bool {
        guard !swiping, query.isEmpty else { return false }
        return visible ? distance <= -28 : distance >= 38
    }

    func body(content: Content) -> some View {
        content
            .environment(\.xauSwipingRow, $activeRow)
            .modifier(XauXatListPan(horizontal: false) { distance in
                if enabled && Self.changesSearch(distance: distance, visible: searching,
                                                 swiping: activeRow != nil, query: query) {
                    withAnimation(.easeOut(duration: 0.20)) { searching = distance > 0 }
                }
            } ended: { _ in })
    }
}

// Reject the other axis before recognition. Filtering in DragGesture.onChanged
// alone can leave a row holding a vertical pan that belongs to the scroll view.
struct XauXatListPan: ViewModifier {
    let horizontal: Bool
    let changed: (CGFloat) -> Void
    let ended: (CGFloat) -> Void
    @Environment(\.xauSwipingRow) private var activeRow
    @State private var token = UUID()

    private func move(_ distance: CGFloat) {
        if horizontal && activeRow.wrappedValue != token { activeRow.wrappedValue = token }
        changed(distance)
    }

    private func finish(_ projected: CGFloat) {
        ended(projected)
        if horizontal && activeRow.wrappedValue == token { activeRow.wrappedValue = nil }
    }

    func body(content: Content) -> some View {
        observed(content).onDisappear {
            if horizontal && activeRow.wrappedValue == token { activeRow.wrappedValue = nil }
        }
    }

    @ViewBuilder private func observed(_ content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.gesture(DirectionalPan(horizontal: horizontal, changed: move, ended: finish))
        } else {
            content.simultaneousGesture(
                DragGesture(minimumDistance: horizontal ? 24 : 8)
                    .onChanged { value in
                        let delta = value.translation
                        guard horizontal == (abs(delta.width) > abs(delta.height) * 1.15) else { return }
                        move(horizontal ? delta.width : delta.height)
                    }
                    .onEnded { value in finish(horizontal ? value.predictedEndTranslation.width : 0) }
            )
        }
    }

    @available(iOS 18.0, *)
    private struct DirectionalPan: UIGestureRecognizerRepresentable {
        let horizontal: Bool
        let changed: (CGFloat) -> Void
        let ended: (CGFloat) -> Void

        func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
            Coordinator(horizontal: horizontal)
        }

        func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
            let pan = UIPanGestureRecognizer()
            pan.maximumNumberOfTouches = 1
            pan.delegate = context.coordinator
            return pan
        }

        func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
            let delta = pan.translation(in: nil)
            switch pan.state {
            case .began, .changed:
                changed(horizontal ? delta.x : delta.y)
            case .ended:
                ended(horizontal ? delta.x + pan.velocity(in: nil).x * 0.2 : 0)
            case .cancelled, .failed:
                ended(0)
            default: break
            }
        }

        final class Coordinator: NSObject, UIGestureRecognizerDelegate {
            let horizontal: Bool
            init(horizontal: Bool) { self.horizontal = horizontal }

            func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
                guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
                let delta = pan.translation(in: nil)
                let direction = delta == .zero ? pan.velocity(in: nil) : delta
                return horizontal == (abs(direction.x) > abs(direction.y) * 1.15)
            }

            func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                                   shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
                // Search observes vertical movement without consuming scrolling or refresh.
                !horizontal && other is UIPanGestureRecognizer
            }
        }
    }
}

private enum XauThreadMoreAction {
    case lock(ConversationLock.Request)
    case archive(ConversationArchive.Entry)
    case remove(DeleteChatPrompt)
}

struct XauThreadDestination: View {
    @Environment(\.scenePhase) private var scene
    @State private var afterDismiss: XauThreadMoreAction?
    @ObservedObject var chat: PairedConversation
    let palette: XauXatPalette
    let contactStyle: Bool
    let label: XauXatChatRow
    @State private var showMoreActions = false
    @State private var lockRequest: ConversationLock.Request?
    @State private var archiveTarget: ConversationArchive.Entry?
    @State private var removal: DeleteChatPrompt?
    @State private var opened = false
    @State private var swipeOffset: CGFloat = 0
    @State private var swipeStartOffset: CGFloat = 0
    @State private var isSwiping = false
    @State private var suppressNextOpen = false
    private let actionWidth: CGFloat = 68
    private var actionsWidth: CGFloat { actionWidth * 4 }

    var body: some View {
        Group {
            if chat.isArchived || (contactStyle && chat.isConversationLocked) {
                EmptyView()
            } else if contactStyle {
                rowButton
                    .background {
                        NavigationLink(isActive: $opened) {
                            XauXatConversationView(chat: chat)
                        } label: { EmptyView() }
                        .hidden()
                    }
            } else {
                swipeableRow
                    .background {
                        NavigationLink(isActive: $opened) {
                            XauXatConversationView(chat: chat)
                        } label: { EmptyView() }
                        .hidden()
                    }
                    .sheet(isPresented: $showMoreActions, onDismiss: presentAfterDismissal) {
                        XauThreadMore(chat: chat, palette: palette) { action in
                            afterDismiss = action
                            showMoreActions = false
                        }
                    }
                    .onChange(of: scene) { if $0 != .active { afterDismiss = nil } }
                    .onChange(of: ObjectIdentifier(chat.bookmark)) { _ in afterDismiss = nil }
                    .modifier(DeleteChatCover(chat: chat, prompt: $removal))
            }
        }
        .xauArchiveCover(chat: chat, target: $archiveTarget)
        .xauLockCover(chat: chat, request: $lockRequest)
        .onDisappear { closeSwipe() }
    }

    // XauXatChatDestination dismisses the options before presenting
    // the next sheet. Keep the exact Next request captured on tap.
    private func presentAfterDismissal() {
        defer { afterDismiss = nil }
        guard scene == .active, !chat.isArchived, chat.stage == .ready,
              chat.snapshot?.phase.hasHistory == true, let afterDismiss else { return }
        switch afterDismiss {
        case .lock(let request):
            if let current = chat.lockRequest(), current.scope == request.scope,
               current.session == request.session, current.expected == request.expected,
               current.action == request.action { lockRequest = request }
        case .archive(let entry):
            if entry == chat.archiveTarget { archiveTarget = entry }
        case .remove(let prompt):
            removal = prompt
        }
    }

    private var rowButton: some View {
        Button {
            if isSwiping || suppressNextOpen {
                suppressNextOpen = false
                return
            }

            if swipeOffset < -1 {
                closeSwipe()
                return
            }

            opened = true
        } label: { label }
        .buttonStyle(.plain)
    }

    private var swipeableRow: some View {
        rowButton
            .environment(\.xauRowRevealed, swipeOffset < -1)
            .background(palette.background)
            .offset(x: swipeOffset)
            .contentShape(Rectangle())
            .modifier(XauXatListPan(horizontal: true, changed: trackSwipe, ended: finishSwipe))
            .accessibilityAction(named: Text("Mais")) { showMoreActions = true }
            .accessibilityAction(named: Text("Arquivar")) { archiveTarget = chat.archiveTarget }
            .accessibilityAction(named: Text("Apagar conversa")) { deleteChat() }
            .accessibilityAction(named: Text(chat.isConversationLocked ? "Destrancar" : "Trancar")) {
                lockRequest = chat.lockRequest()
            }
            .overlay(alignment: .trailing) {
                if swipeOffset < -1 {
                    swipeActions
                        .frame(width: min(actionsWidth, abs(swipeOffset)))
                        .clipped()
                        .allowsHitTesting(swipeOffset <= -(actionsWidth * 0.85))
                }
            }
            .clipped()
    }

    private var swipeActions: some View {
        HStack(spacing: 0) {
            swipeAction(title: "Mais", systemImage: "ellipsis", foreground: palette.ink, background: palette.raised) {
                closeSwipe()
                showMoreActions = true
            }
            swipeAction(title: "Arquivar", systemImage: "archivebox.fill", foreground: palette.ink,
                        background: palette.surface) {
                closeSwipe()
                archiveTarget = chat.archiveTarget
            }
            swipeAction(title: chat.isConversationLocked ? "Destrancar" : "Trancar",
                        systemImage: chat.isConversationLocked ? "lock.open.fill" : "lock.fill",
                        foreground: palette.ivoryInk, background: palette.ivory) {
                closeSwipe()
                lockRequest = chat.lockRequest()
            }
            swipeAction(title: "Apagar", systemImage: "trash.fill", foreground: .white,
                        background: .red, action: deleteChat)
        }
        .frame(width: actionsWidth)
        .frame(maxHeight: .infinity)
    }

    private func deleteChat() {
        closeSwipe()
        removal = DeleteChatPrompt(chat)
    }

    private func swipeAction(
        title: LocalizedStringKey,
        systemImage: String,
        foreground: Color,
        background: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.system(size: 17, weight: .semibold))

                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .foregroundStyle(foreground)
            .frame(width: actionWidth)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(background)
    }

    private func trackSwipe(_ horizontal: CGFloat) {
        if !isSwiping {
            isSwiping = true
        }
        swipeOffset = min(0, max(-actionsWidth, swipeStartOffset + horizontal))
    }

    private func finishSwipe(_ projected: CGFloat) {
        guard isSwiping else { return }
        let predicted = swipeStartOffset + projected
        let shouldOpen: Bool
        if swipeStartOffset < 0 {
            shouldOpen = predicted < -(actionsWidth * 0.65)
        } else {
            shouldOpen =
                swipeOffset < -(actionsWidth * 0.30) ||
                predicted < -(actionsWidth * 0.45)
        }

        let target: CGFloat = shouldOpen ? -actionsWidth : 0

        swipeStartOffset = target
        suppressNextOpen = isSwiping

        withAnimation(.easeOut(duration: 0.18)) {
            swipeOffset = target
        }

        DispatchQueue.main.async {
            isSwiping = false
        }

        if suppressNextOpen {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.20) {
                suppressNextOpen = false
            }
        }
    }

    private func closeSwipe() {
        isSwiping = false
        swipeStartOffset = 0

        withAnimation(.easeOut(duration: 0.16)) {
            swipeOffset = 0
        }
    }

}

private struct XauThreadMore: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @ObservedObject var chat: PairedConversation
    let palette: XauXatPalette
    let choose: (XauThreadMoreAction) -> Void

    var body: some View {
        if scene == .active, !chat.isArchived, chat.stage == .ready, let snapshot = chat.snapshot, snapshot.phase.hasHistory {
            menu(snapshot.contactName, image: snapshot.photo?.thumbnail)
        } else {
            palette.background.ignoresSafeArea()
        }
    }

    private func menu(_ name: String, image: CGImage?) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 13) {
                XauXatAvatar(placement: .more, image: image)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: name)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)

                    Text("Opções da conversa")
                        .font(.system(size: 13))
                        .foregroundStyle(palette.muted)
                }

                Spacer()
            }
            .padding(.horizontal, 22)
            .padding(.top, 18)
            .padding(.bottom, 16)

            divider

            ViewThatFits(in: .vertical) {
                options.fixedSize(horizontal: false, vertical: true)
                ScrollView { options }
            }

            Spacer(minLength: 8)

            Button {
                dismiss()
            } label: {
                Text("Cancelar")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.ink)
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
                    .background(
                        palette.raised,
                        in: RoundedRectangle(
                            cornerRadius: 15,
                            style: .continuous
                        )
                    )
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 22)
            .padding(.bottom, 12)
        }
        .background(palette.background.ignoresSafeArea())
        .privacySensitive()
    }

    private var options: some View {
        VStack(spacing: 0) {
            Button(action: chat.toggleMute) {
                moreRow(title: chat.mute.title, systemImage: chat.mute.icon)
            }
            .buttonStyle(.plain)
            .disabled(chat.changingMute)
            .accessibilityIdentifier("xauxat.more.mute")
            insetDivider
            Button {
                if let entry = chat.archiveTarget { choose(.archive(entry)) }
            } label: {
                moreRow(title: "Arquivar conversa", systemImage: "archivebox", destructive: false)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("xauxat.more.archive")
            insetDivider
            Button {
                if let request = chat.lockRequest() { choose(.lock(request)) }
            } label: {
                moreRow(title: chat.isConversationLocked ? "Destrancar conversa" : "Trancar conversa",
                        systemImage: chat.isConversationLocked ? "lock.open" : "lock", destructive: false)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("xauxat.more.lock")
            insetDivider
            Button(role: .destructive) { choose(.remove(DeleteChatPrompt(chat))) } label: {
                moreRow(title: "Apagar conversa", systemImage: "bubble.left", destructive: true)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("xauxat.more.deleteChat")
            insetDivider
            Button(role: .destructive) { choose(.remove(DeleteChatPrompt(chat, contact: true))) } label: {
                moreRow(title: "Apagar contacto", systemImage: "person.crop.circle.badge.xmark", destructive: true)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("xauxat.more.deleteContact")
        }
    }

    private var divider: some View {
        Rectangle()
            .fill(palette.line.opacity(0.45))
            .frame(height: 0.5)
    }

    private var insetDivider: some View {
        Rectangle()
            .fill(palette.line.opacity(0.45))
            .frame(height: 0.5)
            .padding(.leading, 58)
    }

    private func moreRow(
        title: String,
        systemImage: String,
        destructive: Bool = false
    ) -> some View {
        HStack(spacing: 15) {
            Image(systemName: systemImage)
                .font(.system(size: 17, weight: .medium))
                .frame(width: 22)

            Text(title)
                .font(.system(size: 15, weight: .medium))

            Spacer()

            if !destructive {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .opacity(0.45)
            }
        }
        .foregroundStyle(
            destructive ? Color.red : palette.ink
        )
        .padding(.horizontal, 22)
        .frame(height: 58)
        .contentShape(Rectangle())
    }
}
