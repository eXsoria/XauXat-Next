// Group search and swipe actions follow XauXatHomeView (370).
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
    @State private var offset: CGFloat = 0
    @State private var start: CGFloat?
    @State private var ignoreTap = false
    private var width: CGFloat { archived ? 78 : 156 }
    private var lockTitle: String { locked ? "Destrancar" : "Trancar" }
    private var archiveTitle: String { archived ? "Mostrar" : "Arquivar" }

    var body: some View {
        Button {
            guard !ignoreTap, start == nil else { return }
            if offset < 0 { close() } else { action(.open) }
        } label: { content() }
        .buttonStyle(.plain)
        .environment(\.xauRowRevealed, offset < -1)
        .background(palette.background)
        .offset(x: offset)
        .contentShape(Rectangle())
        .modifier(XauXatListPan(horizontal: true, changed: move, ended: end))
        .contextMenu {
            Button { perform(.archive) } label: { Label(archiveTitle, systemImage: "archivebox") }
            if !archived {
                Button { perform(.lock) } label: { Label(lockTitle, systemImage: locked ? "lock.open" : "lock") }
            }
        }
        .accessibilityAction(named: Text(archiveTitle)) { perform(.archive) }
        .overlay(alignment: .trailing) {
            if offset < -1 {
                HStack(spacing: 0) {
                    item(archiveTitle, symbol: "archivebox.fill", option: .archive)
                        .foregroundStyle(palette.ink).background(palette.surface)
                    if !archived {
                        item(lockTitle, symbol: locked ? "lock.open.fill" : "lock.fill", option: .lock)
                            .foregroundStyle(palette.ivoryInk).background(palette.ivory)
                    }
                }
                .frame(width: width)
                .frame(width: -offset, alignment: .leading).clipped()
                .allowsHitTesting(offset <= -width * 0.85)
            }
        }
        .clipped()
        .onDisappear(perform: close)
    }

    private func item(_ title: String, symbol: String, option: Action) -> some View {
        Button { perform(option) } label: {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 17, weight: .semibold))
                Text(verbatim: title).font(.system(size: 11, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.75)
            }
            .frame(width: 78).frame(maxHeight: .infinity).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func perform(_ option: Action) {
        close()
        action(option)
    }

    private func move(_ distance: CGFloat) {
        if start == nil { start = offset }
        offset = min(0, max(-width, (start ?? 0) + distance))
    }

    private func end(_ projected: CGFloat) {
        guard let start else { return }
        let show = start < 0 ? start + projected < -width * 0.65 :
            offset < -width * 0.30 || projected < -width * 0.45
        self.start = nil
        ignoreTap = true
        withAnimation(.easeOut(duration: 0.18)) { offset = show ? -width : 0 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { ignoreTap = false }
    }

    private func close() {
        start = nil
        withAnimation(.easeOut(duration: 0.18)) { offset = 0 }
    }
}
