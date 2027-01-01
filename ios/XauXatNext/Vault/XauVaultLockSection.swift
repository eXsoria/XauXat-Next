// XauXat 8d263036 · LocalAuth/VaultPINView.swift · VaultLockOptions (AGPL-3.0)
// VaultLockSection and VaultLockOptions, XauXat 370, VaultPINView.swift.
// See ios/NOTICE.md. Only the authenticated profile's personal vaults appear.
import SwiftUI

@MainActor
struct XauVaultLockSection: View {
    @EnvironmentObject private var profile: XauProfile
    @Environment(\.scenePhase) private var phase
    @State private var headers: [PersonalVault.Header]?
    @State private var owner: UUID?
    @State private var request: VaultRequest?
    @State private var failed = false
    @State private var generation = UUID()

    var body: some View {
        XauXatSettingsSection {
            if let headers, let owner, owner == profile.slotID, phase == .active {
                controls(headers)
            } else if failed {
                Button("Cofre indisponível. Tentar novamente") { reload() }
                    .buttonStyle(XauXatSettingsActionStyle())
            } else {
                ProgressView().xauXatSettingsField()
            }
        } header: {
            Text("Bloqueio do cofre")
        } footer: {
            if headers?.isEmpty == true {
                Text("Escolhe a proteção para criar o teu primeiro cofre pessoal.")
            } else {
                Text("Cada cofre pessoal mantém a sua proteção. Confirma o método atual antes de o alterar. As notas e os ficheiros mantêm-se.")
            }
        }
        .privacySensitive()
        .disabled(request != nil || profile.busy)
        .sheet(item: $request, onDismiss: reload) { item in
            if phase == .active, profile.slotID == item.scope.owner {
                PersonalVaultView(request: item, profile: profile).id(item.id)
            }
        }
        .task(id: generation) { await load(generation) }
        .onChange(of: phase) { _ in reload() }
        .onChange(of: profile.slotID) { _ in reload() }
        .onDisappear(perform: reload)
    }

    @ViewBuilder private func controls(_ values: [PersonalVault.Header]) -> some View {
        if let first = values.first {
            let individual = PersonalVault.LockChange.individual(in: values)
            Toggle("Definir individualmente para cada cofre", isOn: Binding(
                get: { individual },
                set: { enabled in start(first, .individual(enabled)) }
            ))
            .xauXatSettingsField()
            .disabled(values.count > 1)
            .accessibilityIdentifier("vault.lock.individual")
            XauXatSettingsDivider()
            if individual {
                ForEach(values) { header in
                    DisclosureGroup {
                        options(header)
                    } label: { Text(verbatim: header.title) }
                    .xauXatSettingsField()
                }
            } else { options(first) }
        } else { options(nil) }
    }

    @ViewBuilder private func options(_ header: PersonalVault.Header?) -> some View {
        option("PIN próprio do cofre", .separate, for: header)
        XauXatSettingsDivider()
        option("Usar o mesmo PIN de desbloqueio do XauXat", .app, for: header)
        XauXatSettingsDivider()
        Button("Apenas Face ID") {}
            .buttonStyle(XauXatSettingsActionStyle())
            .disabled(true)
            .accessibilityHint("Esta opção não está disponível nesta versão.")
        if header?.method == .separate {
            XauXatSettingsDivider()
            Button("Alterar PIN do cofre") { start(header, .renewPIN) }
                .buttonStyle(XauXatSettingsActionStyle())
                .accessibilityIdentifier("vault.lock.change")
        }
    }

    private func option(_ title: LocalizedStringKey, _ method: PersonalVault.Lock,
                        for header: PersonalVault.Header?) -> some View {
        let checked = header?.method == method
        return Button { start(header, .use(method)) } label: {
            HStack {
                Text(title)
                    .multilineTextAlignment(.leading)
                Spacer()
                if checked { Image(systemName: "checkmark") }
            }
            .xauXatSettingsField()
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(checked)
        .accessibilityAddTraits(checked ? .isSelected : [])
        .accessibilityIdentifier(method == .app ? "vault.lock.app" : "vault.lock.separate")
    }

    private func reload() {
        request?.scope.view.revoke()
        request = nil
        headers = nil
        owner = nil
        generation = UUID()
        failed = false
    }

    private func load(_ ticket: UUID) async {
        guard phase == .active, let id = profile.slotID else { return }
        do {
            let scope = try PersonalVault.Scope(owner: id, account: profile.vaultPermit(for: id))
            defer { scope.view.revoke() }
            let values = try await VaultStore.shared.headers(scope)
            try scope.check()
            guard ticket == generation, phase == .active, profile.slotID == id else { return }
            owner = id
            headers = values
        } catch {
            if ticket == generation && !Task.isCancelled && profile.slotID == id { failed = true }
        }
    }

    private func start(_ header: PersonalVault.Header?, _ change: PersonalVault.LockChange) {
        guard phase == .active, let owner, owner == profile.slotID, !profile.busy, request == nil,
              let headers, let permit = try? profile.vaultPermit(for: owner) else { return }
        if let header {
            guard (try? header.changing(change, among: headers)) != nil else { return }
        } else {
            guard headers.isEmpty, case .use = change else { return }
        }
        request = VaultRequest(scope: .init(owner: owner, account: permit), previous: headers,
                               header: header, action: .protection(change))
    }
}
