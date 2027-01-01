// eXsoria/XauXat 8d263036 · XauXatHomeView.swift · AGPL-3.0
// Adaptado de XauXatNotesView, apps/ios/Shared/Views/XauXatHomeView.swift,
// eXsoria/XauXat 141caa446 (build 368). Ver ios/NOTICE.md e LICENSE.reference.
import SwiftUI

struct VaultRequest: Identifiable {
    enum Action: Equatable { case open, edit, protection(PersonalVault.LockChange), clear }
    let id = UUID()
    let scope: PersonalVault.Scope
    let previous: [PersonalVault.Header]
    let header: PersonalVault.Header?
    let action: Action
    var vault: UUID { header?.id ?? id }
}

struct XauXatVaultView: View {
    @ObservedObject var directory: XauConversations
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var phase
    @EnvironmentObject private var profile: XauProfile
    @State private var unavailable = false
    @State private var request: VaultRequest?
    @State private var headers: [PersonalVault.Header]?
    @State private var owner: UUID?
    @State private var failed = false
    @State private var selected: Set<UUID>?
    @State private var pending: PersonalVault.Selection?
    @State private var batch: XauVaultSelection?
    private var palette: XauXatPalette { XauXatPalette(colorScheme) }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 4) {
                if phase == .active, let headers, owner == profile.slotID {
                    if headers.isEmpty { row(nil, primary: true) }
                    if let selected { selectionBar(headers, selected: selected) }
                    ForEach(headers) { header in
                        let primary = headers.first?.id == header.id
                        if let selected {
                            let checked = selected.contains(header.id)
                            HStack {
                                Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 22))
                                    .foregroundStyle(checked ? palette.ink : palette.muted)
                                row(header, primary: primary).allowsHitTesting(false)
                            }
                            .contentShape(Rectangle())
                            .onTapGesture {
                                if checked { self.selected?.remove(header.id) }
                                else { self.selected?.insert(header.id) }
                            }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(Text(verbatim: header.title))
                            .accessibilityAddTraits(checked ? [.isButton, .isSelected] : [.isButton])
                        } else { row(header, primary: primary) }
                    }
                } else if failed {
                    Text("Cofre indisponível").foregroundStyle(palette.muted)
                    Button("Tentar novamente") { Task { await reload() } }
                } else {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 74)
                }
                Button {
                    guard let headers, PersonalVault.Plan.current.canCreate(existing: headers.count) else {
                        unavailable = true
                        return
                    }
                    start(nil, .edit)
                } label: {
                    Label("Adicionar cofre", systemImage: "plus.circle")
                        .font(.headline)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 16)
                }
                .accessibilityIdentifier("xauxat.vault.add")
                .disabled(headers == nil || selected != nil || phase != .active || owner != profile.slotID)

                if selected == nil {
                    Divider().padding(.vertical, 10)
                    Text("Cofres partilhados")
                        .font(.headline)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityAddTraits(.isHeader)
                    if phase == .active, let account = profile.slotID {
                        XauSharedVaultList(owner: account, profile: profile, directory: directory,
                                           groups: directory.groups, vaults: directory.groups.vaults, palette: palette)
                            .id(account)
                            .disabled(selected != nil)
                    }
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(palette.ink)
            .padding(.horizontal, 22)
        }
        .task(id: profile.slotID) { await reload() }
        .onChange(of: phase) { value in
            if value == .active { Task { await reload() } } else { lock() }
        }
        .onChange(of: profile.slotID) { _ in
            lock()
        }
        .onDisappear { lock() }
        .sheet(item: $request, onDismiss: { Task { await reload() } }) { item in
            PersonalVaultView(request: item, profile: profile)
        }
        .sheet(item: $batch, onDismiss: { Task { await reload() } }) { target in
            XauVaultSelectionSheet(batch: target, profile: profile, current: { count in
                phase == .active && batch?.id == target.id && owner == profile.slotID &&
                    target.selection.current(owner: profile.slotID, headers: headers, selected: selected, completed: count)
            }, completed: { id in
                guard batch?.id == target.id else { return }
                selected?.remove(id)
                if selected?.isEmpty == true { selected = nil }
            })
        }
        .alert(item: $pending) { selection in
            Alert(title: Text("Limpar os cofres selecionados?"),
                  message: Text(verbatim: selection.warning),
                  primaryButton: .destructive(Text("Apagar conteúdo")) { confirm(selection) },
                  secondaryButton: .cancel(Text("Cancelar")))
        }
        .xauUnavailable($unavailable)
    }

    private func lock() {
        batch?.scope.view.revoke()
        batch = nil
        pending = nil
        selected = nil
        request?.scope.view.revoke()
        request = nil
        owner = nil
        headers = nil
    }

    @MainActor private func reload() async {
        guard phase == .active, let id = profile.slotID else { lock(); return }
        do {
            let scope = try PersonalVault.Scope(owner: id, account: profile.vaultPermit(for: id))
            let values = try await VaultStore.shared.headers(scope)
            try scope.check()
            guard phase == .active, id == profile.slotID else { return }
            if owner != id || headers != values { selected = nil }
            headers = values
            owner = id
            failed = false
        } catch {
            if !Task.isCancelled, profile.slotID == id { headers = nil; failed = true }
        }
    }

    @MainActor private func start(_ header: PersonalVault.Header?, _ action: VaultRequest.Action) {
        guard phase == .active, let owner, owner == profile.slotID,
              selected == nil, batch == nil,
              let headers, let permit = try? profile.vaultPermit(for: owner) else { return }
        request = VaultRequest(scope: .init(owner: owner, account: permit), previous: headers,
                               header: header, action: action)
    }

    private func selectionBar(_ values: [PersonalVault.Header], selected: Set<UUID>) -> some View {
        HStack {
            Button("Cancelar") { self.selected = nil }
            Spacer()
            Button("Selecionar tudo") { self.selected = Set(values.map(\.id)) }
            Spacer()
            Button(role: .destructive) {
                guard phase == .active, let owner, owner == profile.slotID else { return }
                pending = PersonalVault.Selection(owner: owner, headers: values, selected: selected)
            } label: {
                Label("Apagar (\(selected.count))", systemImage: "trash")
            }
            .disabled(selected.isEmpty)
            .accessibilityIdentifier("vault.selection.clear")
        }
        .font(.subheadline)
        .frame(minHeight: 44)
    }

    @MainActor private func confirm(_ selection: PersonalVault.Selection) {
        guard phase == .active, owner == profile.slotID, batch == nil, request == nil,
              selection.current(owner: owner, headers: headers, selected: selected, completed: 0),
              let permit = try? profile.vaultPermit(for: selection.owner) else { return }
        batch = XauVaultSelection(selection: selection, account: permit)
    }

    private func row(_ header: PersonalVault.Header?, primary: Bool) -> some View {
        let tint = header?.tint?.color
        return HStack(spacing: 12) {
            Button { start(header, .open) } label: {
                HStack(spacing: 14) {
                    Image(systemName: "lock.square.fill")
                        .font(.system(size: 19, weight: .medium))
                        .foregroundStyle(tint ?? palette.ivoryInk)
                        .frame(width: 50, height: 50)
                        .background(tint?.opacity(0.16) ?? palette.ivory, in: Circle())
                    VStack(alignment: .leading, spacing: 5) {
                        Text(verbatim: header?.title ?? "Cofre")
                            .font(.headline)
                            .foregroundStyle(palette.ink)
                            .lineLimit(1)
                        if primary && (headers?.count ?? 0) > 1 {
                            Text("Cofre principal").font(.subheadline).foregroundStyle(palette.muted)
                        }
                        Text(header == nil ? "Definir proteção" : "Só tu podes aceder a este cofre.")
                            .font(.subheadline)
                            .foregroundStyle(palette.muted)
                    }
                    Spacer()
                }
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .accessibilityIdentifier(primary ? "xauxat.vault.primary" : "xauxat.vault.additional")
            .contextMenu {
                if let header {
                    Button { selected = [header.id] } label: {
                        Label("Selecionar mais", systemImage: "checkmark.circle")
                    }
                    .accessibilityIdentifier("vault.selection.start")
                }
            }
            if selected == nil {
                options(header, primary: primary)
            }
        }
    }

    private func options(_ header: PersonalVault.Header?, primary: Bool) -> some View {
        Menu {
            Button { start(header, .edit) } label: {
                Label("Editar cofre", systemImage: "pencil")
            }
            if header?.method == .separate {
                Button { start(header, .protection(.renewPIN)) } label: {
                    Label("Alterar PIN do cofre", systemImage: "key")
                }
            }
            if header != nil {
                Button(role: .destructive) { start(header, .clear) } label: {
                    Label("Limpar cofre", systemImage: "trash")
                }
                .accessibilityIdentifier("vault.clear")
            }
        } label: {
            Image(systemName: "ellipsis").foregroundStyle(palette.ink).frame(width: 44, height: 44)
        }
        .accessibilityLabel("Opções do cofre")
        .accessibilityIdentifier(primary ? "xauxat.vault.options" : "xauxat.vault.additional.options")
    }
}
