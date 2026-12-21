// Adaptado em 21-12-2026 de XauXatHomeView.swift, eXsoria/XauXat 141caa446.
// Uma sessão sintética substitui o armazenamento e o cliente. Ver Vault.md e LICENSE.reference.
import SwiftUI

struct XauXatNotesView: View {
    let palette: XauXatPalette
    @Binding var inbox: DemoInbox
    @Environment(\.scenePhase) private var phase
    @State private var destination: String?
    @State private var editing: VaultDraft?
    @State private var challenge: Challenge?
    @State private var resume: (() -> Void)?
    @State private var selected: Set<String>?
    @State private var confirmDelete = false
    @State private var needsSetup = false
    @State private var stagedPIN = DemoAccess()
    @State private var confirmJoin = false
    @State private var epoch = UUID()

    private struct Challenge: Identifiable {
        let id = UUID()
        let scope: DemoAccess.Scope
        let title: String
        let change: Bool
        var staging = false
        var verificationOnly = false
        let granted: () -> Void
    }

    private var folders: [DemoThread] { inbox.threads.filter { $0.isVault && !$0.vault.shared } }
    private var shared: [DemoThread] { inbox.threads.filter { $0.isVault && $0.vault.shared } }
    private var targets: [DemoThread] { folders.filter { selected?.contains($0.id) == true } }

    var body: some View {
        VStack(spacing: 0) {
            if selected != nil { deletionBar }
            Text("Cofre")
                .font(.system(size: 32, weight: .bold))
                .foregroundStyle(palette.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 22)
                .padding(.top, 4)
                .padding(.bottom, 18)
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(folders) { folder in localRow(folder) }
                    Button {
                        editing = VaultDraft(name: "Cofre \(folders.count + 1)")
                    } label: {
                        Label("Adicionar cofre", systemImage: "plus.circle")
                            .font(.headline)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 16)
                    }
                    .disabled(selected != nil)
                    .accessibilityIdentifier("xauxat.vault.add")
                    if selected == nil { sharedSection }
                }
                .buttonStyle(.plain)
                .foregroundStyle(palette.ink)
                .padding(.horizontal, 22)
            }
        }
        .background(destinationLink)
        .sheet(item: $editing, onDismiss: resumeAfterDismissal) { draft in
            VaultEditor(draft: draft) { value in
                editing = nil
                if value.existing {
                    save(value)
                } else {
                    resume = { prepare(value) }
                }
            }
        }
        .sheet(item: $challenge, onDismiss: resumeAfterDismissal) { request in
            if request.verificationOnly && !inbox.access.has(request.scope) {
                Text("Abre o cofre e configura o PIN antes de apagar o conteúdo.")
            } else {
                DemoPIN(access: request.staging ? $stagedPIN : $inbox.access, scope: request.scope,
                        title: request.title, titleIsName: true, change: request.change) {
                    guard phase == .active else { return }
                    resume = request.granted
                }
            }
        }
        .onChange(of: phase) { if $0 == .background { reset() } }
        .onDisappear {
            // Navigation into an authorised vault must keep its link alive.
            if destination == nil { reset() }
        }
    }

    private var destinationLink: some View {
        NavigationLink(isActive: Binding(
            get: { destination != nil },
            set: { if !$0 { destination = nil } }
        )) {
            if let id = destination {
                VaultRoom(id: id, inbox: $inbox).id(id)
            }
        } label: { EmptyView() }
    }

    private func localRow(_ folder: DemoThread) -> some View {
        let tint = folder.vault.tint.flatMap(VaultTint.init(rawValue:))?.color
        return HStack(spacing: 12) {
            Button {
                if selected != nil {
                    if selected?.remove(folder.id) == nil { selected?.insert(folder.id) }
                } else {
                    open(folder.id)
                }
            } label: {
                HStack(spacing: 14) {
                    if let selected {
                        Image(systemName: selected.contains(folder.id) ? "checkmark.circle.fill" : "circle")
                    }
                    Image(systemName: "lock.square.fill")
                        .font(.system(size: 19, weight: .medium))
                        .foregroundStyle(tint ?? palette.ivoryInk)
                        .frame(width: 50, height: 50)
                        .background(tint?.opacity(0.16) ?? palette.ivory, in: Circle())
                    VStack(alignment: .leading, spacing: 5) {
                        Text(folder.name).font(.headline).foregroundStyle(palette.ink).lineLimit(1)
                        if folder.id == "notas" && folders.count > 1 {
                            Text("Cofre principal").font(.subheadline).foregroundStyle(palette.muted)
                        }
                        Text("Notas de exemplo. Sem proteção real.").font(.subheadline).foregroundStyle(palette.muted)
                    }
                    Spacer()
                }
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .accessibilityIdentifier("thread.\(folder.id)")
            .contextMenu { Button("Selecionar") { selected = [folder.id] } }
            if selected == nil {
                Menu {
                    Button {
                        authorize(folder.id, title: folder.name) {
                            if let current = folders.first(where: { $0.id == folder.id }) {
                                editing = VaultDraft(folder: current)
                            }
                        }
                    } label: { Label("Editar cofre", systemImage: "pencil") }
                    if inbox.access.has(.thread(folder.id)) {
                        Button {
                            authorize(folder.id, title: "Alterar PIN do cofre", change: true) {}
                        } label: { Label("Alterar PIN do cofre", systemImage: "key") }
                    }
                    Button { selected = [folder.id] } label: { Label("Selecionar", systemImage: "checkmark.circle") }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 44, height: 44)
                }
                .accessibilityLabel("Opções do cofre")
                .accessibilityIdentifier("xauxat.vault.options.\(folder.id)")
            }
        }
    }

    private var deletionBar: some View {
        HStack {
            Button("Cancelar") { selected = nil }
            Spacer()
            Button("Selecionar tudo") { selected = Set(folders.map(\.id)) }
            Spacer()
            Button(role: .destructive) {
                if VaultDeletion(targets.map(\.id), in: inbox) == nil { needsSetup = true }
                else { confirmDelete = true }
            } label: {
                Label("Apagar (\(targets.count))", systemImage: "trash")
            }
            .disabled(targets.isEmpty)
            .accessibilityIdentifier("xauxat.vault.delete")
        }
        .font(.subheadline).padding(.horizontal, 22).frame(minHeight: 44)
        .alert("Configura primeiro os cofres selecionados", isPresented: $needsSetup) {
            Button("Fechar", role: .cancel) {}
        } message: {
            Text("Abre cada cofre e configura o PIN antes de apagar o conteúdo. Todas as notas foram mantidas.")
        }
        .alert("Apagar o conteúdo dos cofres?", isPresented: $confirmDelete) {
            Button("Apagar", role: .destructive) {
                guard let batch = VaultDeletion(targets.map(\.id), in: inbox) else {
                    needsSetup = true
                    return
                }
                clearAfterVerification(batch)
            }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Os cofres e os PIN serão mantidos.\n\n" + targets.map(\.name).joined(separator: "\n"))
        }
    }

    private func clearAfterVerification(_ batch: VaultDeletion) {
        guard selected == batch.ids, batch.valid(in: inbox) else { needsSetup = true; return }
        if let id = batch.next {
            guard let folder = folders.first(where: { $0.id == id }) else { return }
            authorize(id, title: folder.name, verificationOnly: true) {
                if let progress = batch.verified(id) { clearAfterVerification(progress) }
            }
        } else if batch.commit(to: &inbox) {
            selected = nil
        }
    }

    private var sharedSection: some View {
        Group {
            Divider().padding(.vertical, 10)
            Text("Cofres partilhados")
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
            ForEach(shared) { thread in
                sharedRow(thread.name, id: thread.id, invited: false)
            }
            if inbox.vaultInvitationPending {
                sharedRow("Fim de semana", id: "convite", invited: true)
                    .alert("Aderir ao cofre partilhado?", isPresented: $confirmJoin) {
                        Button("Aderir") {
                            guard inbox.vaultInvitationPending else { return }
                            prepare(VaultDraft(name: "Fim de semana", membership: .member))
                        }
                        Button("Recusar convite", role: .destructive) { inbox.vaultInvitationPending = false }
                        Button("Cancelar", role: .cancel) {}
                    } message: { Text(vaultNotice) }
            }
            Button { editing = VaultDraft(name: "", membership: .owner) } label: {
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
    }

    private func sharedRow(_ name: String, id: String, invited: Bool) -> some View {
        Button {
            if invited { confirmJoin = true } else { open(id) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "person.2.fill")
                    .frame(width: 44, height: 44)
                    .background(palette.raised, in: Circle())
                VStack(alignment: .leading, spacing: 4) {
                    Text(name).font(.headline).lineLimit(1)
                    Text(invited ? "Aderir ao cofre partilhado" : "Cofre partilhado")
                        .font(.caption).foregroundStyle(palette.muted)
                }
                Spacer()
                Image(systemName: invited ? "person.badge.plus" : "lock.fill").foregroundStyle(palette.muted)
            }
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("xauxat.vault.shared.\(id)")
    }

    private func prepare(_ draft: VaultDraft) {
        guard !draft.existing, !inbox.threads.contains(where: { $0.id == draft.id }) else { return }
        let create = {
            stagedPIN = inbox.access
            authorize(draft.id, title: draft.name, staging: true) { save(draft) }
        }
        if inbox.access.has(.app) {
            challenge = Challenge(scope: .app, title: "Confirmar PIN da aplicação", change: false, granted: create)
        } else { create() }
    }

    private func save(_ draft: VaultDraft) {
        guard phase == .active, !draft.name.isEmpty else { return }
        if draft.existing {
            guard inbox.access.has(.thread(draft.id)),
                  let index = inbox.threads.firstIndex(where: { $0.id == draft.id && $0.isVault && !$0.vault.shared }) else { return }
            inbox.threads[index].name = draft.name
            inbox.threads[index].vault.tint = draft.tint.rawValue
        } else {
            guard !inbox.threads.contains(where: { $0.id == draft.id }) else { return }
            var thread = DemoThread(id: draft.id, name: draft.name, kind: .vault, bio: "", unread: 0, messages: [])
            thread.vault.membership = draft.membership
            thread.vault.tint = draft.tint.rawValue
            if draft.membership == .member {
                thread.vault.members = ["ines"]
                thread.vault.files = [DemoVault.File(name: "Percurso de domingo.txt")]
            }
            _ = inbox.createVault(thread, staged: stagedPIN)
        }
    }

    private func authorize(_ id: String, title: String, change: Bool = false, staging: Bool = false,
                           verificationOnly: Bool = false, granted: @escaping () -> Void) {
        let current = epoch
        challenge = Challenge(scope: .thread(id), title: title, change: change, staging: staging,
                              verificationOnly: verificationOnly) {
            guard phase == .active, epoch == current else { return }
            granted()
        }
    }

    private func open(_ id: String) {
        authorize(id, title: "Abrir cofre") {
            guard inbox.threads.contains(where: { $0.id == id && $0.isVault }) else { return }
            destination = id
        }
    }

    private func resumeAfterDismissal() {
        let action = resume
        resume = nil
        if phase == .active { action?() }
        if challenge?.staging != true { stagedPIN = DemoAccess() }
    }

    private func reset() {
        stagedPIN = DemoAccess()
        needsSetup = false
        epoch = UUID()
        resume = nil
        editing = nil
        challenge = nil
        destination = nil
        selected = nil
        confirmDelete = false
        confirmJoin = false
    }
}
