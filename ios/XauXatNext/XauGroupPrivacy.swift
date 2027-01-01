// Group search and swipe actions follow XauXatHomeView (370).
// Interface de eXsoria/XauXat 8d263036, XauXatHomeView.swift (AGPL-3.0-only).
import SwiftUI

@MainActor
struct XauGroupChallengeView: View {
    @ObservedObject var gate: XauGroupChallenge

    var body: some View {
        XauProtectionSheet(action: gate.protectionAction) {
            XauConversationLock(chat: gate, request: gate.request, linkedArchivePIN: gate.linkedArchivePIN)
                .id(gate.request.id)
        }
    }
}

@MainActor
struct XauGroupArchiveSetting: View {
    @ObservedObject var groups: XauGroups
    @EnvironmentObject private var profile: XauProfile
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scene
    @State private var challenge: XauGroupChallenge?
    @State private var changedOwner: UUID?
    @State private var saved = false

    private var method: String? {
        switch groups.privacy?.archiveStamp?.method {
        case .appPIN: return "PIN da aplicação"
        case .separatePIN: return "PIN próprio"
        case nil: return nil
        }
    }

    var body: some View {
        Button {
            guard scene == .active, let owner = profile.slotID, owner == groups.owner else { return }
            challenge = XauGroupChallenge(.configure, groups: groups, profile: profile) { result in
                if case .changed = result, profile.slotID == owner { changedOwner = owner }
            }
        } label: {
            XauXatSettingsRow(palette: XauXatPalette(scheme), symbol: "number", title: "PIN dos grupos arquivados",
                              value: groups.owner == profile.slotID ? method : nil)
        }
        .disabled(groups.privacy == nil || groups.owner != profile.slotID)
        .accessibilityIdentifier("xauxat.settings.archivePIN")
        .sheet(item: $challenge, onDismiss: {
            saved = scene == .active && changedOwner != nil && changedOwner == profile.slotID
            changedOwner = nil
        }) { XauGroupChallengeView(gate: $0) }
        .alert("Definições alteradas", isPresented: $saved) { Button("OK", role: .cancel) {} }
        .onChange(of: profile.slotID) { _ in reset() }
        .onChange(of: scene) { if $0 != .active { reset() } }
    }

    private func reset() {
        challenge = nil
        changedOwner = nil
        saved = false
    }
}

struct XauGroupRowActions<Content: View>: View {
    enum Action { case open, lock, archive }
    let palette: XauXatPalette
    let locked: Bool
    let archived: Bool
    let action: (Action) -> Void
    @ViewBuilder let content: () -> Content
    @State private var swipeOffset: CGFloat = 0
    @State private var swipeStartOffset: CGFloat = 0
    @State private var isSwiping = false
    @State private var suppressNextOpen = false
    private let actionWidth: CGFloat = 68
    private var actionsWidth: CGFloat { archived ? actionWidth : actionWidth * 2 }
    private var lockTitle: String { locked ? "Destrancar" : "Trancar" }
    private var archiveTitle: String { archived ? "Mostrar" : "Arquivar" }

    var body: some View {
        Button {
            if isSwiping || suppressNextOpen {
                suppressNextOpen = false
                return
            }

            if swipeOffset < -1 {
                closeSwipe()
                return
            }

            action(.open)
        } label: { content() }
        .buttonStyle(.plain)
        .environment(\.xauRowRevealed, swipeOffset < -1)
        .background(palette.background)
        .offset(x: swipeOffset)
        .contentShape(Rectangle())
        .modifier(XauXatListPan(horizontal: true, changed: trackSwipe, ended: finishSwipe))
        .contextMenu {
            Button { perform(.archive) } label: { Label(archiveTitle, systemImage: "archivebox") }
            if !archived {
                Button { perform(.lock) } label: { Label(lockTitle, systemImage: locked ? "lock.open" : "lock") }
            }
        }
        .accessibilityAction(named: Text(archiveTitle)) { perform(.archive) }
        .overlay(alignment: .trailing) {
            if swipeOffset < -1 {
                swipeActions
                    .frame(width: min(actionsWidth, abs(swipeOffset)))
                    .clipped()
                    .allowsHitTesting(swipeOffset <= -(actionsWidth * 0.85))
            }
        }
        .clipped()
        .onDisappear { isSwiping = false; closeSwipe() }
    }

    private var swipeActions: some View {
        HStack(spacing: 0) {
            swipeAction(title: LocalizedStringKey(archiveTitle), systemImage: "archivebox.fill",
                        foreground: palette.ink, background: palette.surface) {
                perform(.archive)
            }
            if !archived {
                swipeAction(title: LocalizedStringKey(lockTitle), systemImage: locked ? "lock.open.fill" : "lock.fill",
                            foreground: palette.ivoryInk, background: palette.ivory) {
                    perform(.lock)
                }
            }
        }
        .frame(width: actionsWidth)
        .frame(maxHeight: .infinity)
    }

    private func perform(_ option: Action) {
        closeSwipe()
        action(option)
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
        swipeStartOffset = 0

        withAnimation(.easeOut(duration: 0.16)) {
            swipeOffset = 0
        }
    }
}
