// Group search and swipe actions follow XauXatHomeView (370).
import SwiftUI

struct XauGroupChallengeView: View {
    @ObservedObject var gate: XauGroupChallenge

    var body: some View {
        XauConversationLock(chat: gate, request: gate.request).id(gate.request.id)
    }
}

struct XauGroupArchiveSetting: View {
    @ObservedObject var groups: XauGroups
    @EnvironmentObject private var profile: XauProfile
    @Environment(\.colorScheme) private var scheme
    @State private var challenge: XauGroupChallenge?

    var body: some View {
        Button {
            challenge = XauGroupChallenge(.configure, groups: groups, profile: profile)
        } label: {
            XauXatSettingsRow(palette: XauXatPalette(scheme), symbol: "number", title: "PIN dos grupos arquivados")
        }
        .disabled(groups.privacy == nil || groups.owner != profile.slotID)
        .accessibilityIdentifier("xauxat.settings.archivePIN")
        .sheet(item: $challenge) { XauGroupChallengeView(gate: $0) }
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
