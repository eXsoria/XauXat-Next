// Based on XauXat 141caa446, SharedVaultFileAlertToggle and GroupChatInfoView.
// 2026-12-21 · local membership, file samples and alerts. See Vault.md and LICENSE.reference.
import SwiftUI

struct VaultRoom: View {
    let id: String
    @Binding var inbox: DemoInbox
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    @State private var showDetails = false

    private var current: DemoThread? { inbox.threads.first { $0.id == id && $0.isVault } }

    var body: some View {
        let palette = XauXatPalette(scheme)
        if let thread = current, inbox.access.has(.thread(id)) {
            VStack(spacing: 0) {
                HStack {
                    Button { showDetails = true } label: {
                        Label(thread.vault.shared ? "Cofre partilhado" : "Ficheiros", systemImage: thread.vault.shared ? "person.2" : "doc")
                    }
                    .accessibilityIdentifier("xauxat.vault.files")
                    Spacer()
                    Button { dismiss() } label: { Label("Trancar", systemImage: "lock.fill") }
                        .accessibilityIdentifier("xauxat.vault.close")
                }
                .font(.subheadline)
                .foregroundStyle(palette.ink)
                .padding(.horizontal, 22)
                .frame(minHeight: 44)
                .background(palette.surface)
                ConversationDestination(id: id, inbox: $inbox)
            }
            .sheet(isPresented: $showDetails) {
                VaultContents(id: id, inbox: $inbox)
            }
        }
    }
}

private struct VaultContents: View {
    let id: String
    @Binding var inbox: DemoInbox
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var preview: DemoVault.File?
    @State private var quota = false
    @State private var alert = false
    @State private var confirming: DemoVault.File?

    private var current: DemoThread? {
        guard inbox.access.has(.thread(id)) else { return nil }
        return inbox.threads.first { $0.id == id && $0.isVault }
    }

    private var contacts: [DemoThread] {
        inbox.threads.filter { $0.kind == .direct && !$0.isBlocked && !$0.isArchived && !$0.isLocked }
    }

    private func modify(_ update: (inout DemoVault) -> Void) {
        guard inbox.access.has(.thread(id)),
              let index = inbox.threads.firstIndex(where: { $0.id == id && $0.isVault }) else { return }
        update(&inbox.threads[index].vault)
    }

    var body: some View {
        NavigationView {
            Group {
                if let thread = current {
                    XauXatSettingsList {
                        if thread.vault.shared { members(thread) }
                        files(thread)
                        if thread.id == "notas" {
                            Section {
                                Toggle("Experimentar limite Free", isOn: Binding(
                                    get: { current?.vault.freePreview == true },
                                    set: { enabled in modify { $0.freePreview = enabled } }
                                ))
                            } footer: {
                                Text("A beta inclui Plus. Na simulação Free cabem cinco ficheiros no cofre principal. As notas não contam para este limite.")
                            }
                        }
                    }
                    .navigationTitle(thread.name)
                } else {
                    Text("Cofre indisponível")
                }
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Concluir") { dismiss() } }
            }
        }
        .navigationViewStyle(.stack)
        .tint(XauXatPalette(scheme).ink)
        .alert("Limite de cinco ficheiros", isPresented: $quota) {
            Button("Fechar", role: .cancel) {}
        } message: { Text("Continuas a poder escrever notas.") }
        .alert("Novo ficheiro no cofre partilhado", isPresented: $alert) {
            Button("Fechar", role: .cancel) {}
        } message: { Text("Aviso de exemplo nesta sessão. Não foi feita nenhuma transferência.") }
        .alert("Apagar apenas a minha cópia?", isPresented: Binding(
            get: { confirming != nil }, set: { if !$0 { confirming = nil } }
        ), presenting: confirming) { file in
            Button("Apagar", role: .destructive) {
                modify { $0.files.removeAll { $0.id == file.id } }
            }
            Button("Cancelar", role: .cancel) {}
        } message: { file in Text(file.name) }
        .sheet(item: $preview) { file in
            NavigationView {
                XauXatSettingsPage {
                    Text("Lista de exemplo\n\nÁgua, fruta, casaco e mapa do percurso.")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .navigationTitle(file.name)
                .toolbar { ToolbarItem(placement: .confirmationAction) {
                    Button("Concluir") { preview = nil }
                } }
            }
            .navigationViewStyle(.stack)
        }
    }

    @ViewBuilder private func members(_ thread: DemoThread) -> some View {
        Section {
            Toggle("Alertar sempre que for adicionado um ficheiro", isOn: Binding(
                get: { current?.vault.fileAlerts == true },
                set: { enabled in modify { $0.fileAlerts = enabled } }
            )).accessibilityIdentifier("xauxat.vault.fileAlerts")
        } footer: { Text(vaultNotice) }
        Section("Membros") {
            Label(thread.vault.membership == .owner ? "Eu · Proprietário" : "Eu · Membro", systemImage: "person.fill")
            ForEach(thread.vault.members, id: \.self) { member in
                HStack {
                    Text(contacts.first { $0.id == member }?.name ?? "Membro indisponível")
                    Spacer()
                    if thread.vault.membership == .owner {
                        Button(role: .destructive) {
                            modify { vault in
                                guard vault.membership == .owner else { return }
                                vault.members.removeAll { $0 == member }
                            }
                        } label: { Image(systemName: "person.badge.minus") }
                        .accessibilityLabel("Remover membro")
                    } else { Text("Proprietário").foregroundStyle(.secondary) }
                }
            }
            if thread.vault.membership == .owner {
                let available = contacts.filter { !thread.vault.members.contains($0.id) }
                Menu {
                    ForEach(available) { person in
                        Button(person.name) {
                            guard contacts.contains(where: { $0.id == person.id }) else { return }
                            modify { vault in
                                guard vault.membership == .owner, !vault.members.contains(person.id) else { return }
                                vault.members.append(person.id)
                            }
                        }
                    }
                } label: { Label("Adicionar membro", systemImage: "person.badge.plus") }
                .disabled(available.isEmpty)
            }
        }
    }

    @ViewBuilder private func files(_ thread: DemoThread) -> some View {
        Section("Ficheiros de exemplo") {
            ForEach(thread.vault.files) { file in
                HStack {
                    Button {
                        guard let item = current?.vault.files.first(where: { $0.id == file.id }) else { return }
                        modify { vault in
                            if let i = vault.files.firstIndex(where: { $0.id == item.id }) { vault.files[i].opened = true }
                        }
                        preview = item
                    } label: { Label(file.name, systemImage: file.opened ? "doc.text" : "doc") }
                    Spacer()
                    Button(role: .destructive) { confirming = file } label: { Image(systemName: "trash") }
                        .accessibilityLabel("Apagar cópia")
                }.buttonStyle(.borderless)
            }
            Button {
                guard let current else { return }
                let existingMedia = current.messages.filter { $0.media?.asset != nil }.count
                guard current.vault.allowsFiles(existingMedia: existingMedia, adding: 1) else {
                    quota = true
                    return
                }
                let next = DemoVault.File(name: "Lista \(UUID().uuidString.prefix(4)).txt")
                modify { $0.files.append(next) }
                alert = current.vault.shared && current.vault.fileAlerts
            } label: {
                Label(thread.vault.shared ? "Simular receção de ficheiro" : "Adicionar ficheiro de exemplo", systemImage: "doc.badge.plus")
            }
            .accessibilityIdentifier("xauxat.vault.addFile")
        }
    }
}
