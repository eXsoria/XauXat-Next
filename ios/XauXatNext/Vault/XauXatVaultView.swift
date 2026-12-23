// Adaptado de XauXatNotesView, apps/ios/Shared/Views/XauXatHomeView.swift,
// eXsoria/XauXat 141caa446 (build 368). Ver ios/NOTICE.md e LICENSE.reference.
import SwiftUI

struct VaultRequest: Identifiable {
    enum Action { case open, edit, changePIN, clear }
    let id = UUID()
    let scope: PersonalVault.Scope
    let previous: [PersonalVault.Header]
    let header: PersonalVault.Header?
    let action: Action
    var vault: UUID { header?.id ?? id }
}

struct XauXatVaultView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var phase
    @EnvironmentObject private var profile: XauProfile
    @State private var unavailable = false
    @State private var request: VaultRequest?
    @State private var headers: [PersonalVault.Header]?
    @State private var owner: UUID?
    @State private var failed = false
    private var palette: XauXatPalette { XauXatPalette(colorScheme) }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 4) {
                if phase == .active, let headers, owner == profile.slotID {
                    if headers.isEmpty { row(nil, primary: true) }
                    ForEach(headers) { header in row(header, primary: headers.first?.id == header.id) }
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
                .disabled(headers == nil)

                Divider().padding(.vertical, 10)
                Text("Cofres partilhados")
                    .font(.headline)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                Button { unavailable = true } label: {
                    HStack {
                        Label("Criar cofre partilhado", systemImage: "person.2.badge.plus")
                        Spacer()
                        Text(verbatim: "Plus").font(.caption.bold()).foregroundStyle(palette.muted)
                    }
                    .font(.headline)
                    .padding(.vertical, 16)
                }
                .accessibilityIdentifier("xauxat.vault.createShared")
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
            request?.scope.view.revoke()
            request = nil
        }
        .onDisappear { lock() }
        .sheet(item: $request, onDismiss: { Task { await reload() } }) { item in
            PersonalVaultView(request: item, profile: profile)
        }
        .xauUnavailable($unavailable)
    }

    private func lock() {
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
            headers = values
            owner = id
            failed = false
        } catch {
            if !Task.isCancelled, profile.slotID == id { headers = nil; failed = true }
        }
    }

    @MainActor private func start(_ header: PersonalVault.Header?, _ action: VaultRequest.Action) {
        guard phase == .active, let owner, owner == profile.slotID,
              let headers, let permit = try? profile.vaultPermit(for: owner) else { return }
        request = VaultRequest(scope: .init(owner: owner, account: permit), previous: headers,
                               header: header, action: action)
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
                Button { unavailable = true } label: {
                    Label("Selecionar mais", systemImage: "checkmark.circle")
                }
            }
            Menu {
                Button { start(header, .edit) } label: {
                    Label("Editar cofre", systemImage: "pencil")
                }
                if header?.method == .separate {
                    Button { start(header, .changePIN) } label: {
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
                Image(systemName: "ellipsis").frame(width: 44, height: 44)
            }
            .accessibilityLabel("Opções do cofre")
            .accessibilityIdentifier(primary ? "xauxat.vault.options" : "xauxat.vault.additional.options")
        }
    }
}
