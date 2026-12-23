// ContactPreferencesView, XauXat 370. See ios/NOTICE.md.
import SwiftUI

@MainActor
struct XauContactPreferences: View {
    typealias Edit = ContactPreferences.Edit
    @ObservedObject var chat: PairedConversation
    let bookmark: ConversationBookmark
    @State private var draft: Edit
    @State private var task: Task<Void, Never>?
    @State private var discard = false
    @State private var unavailable = false
    @State private var issue: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene

    init(chat: PairedConversation, bookmark: ConversationBookmark, original: ContactPreferences) {
        self.chat = chat
        self.bookmark = bookmark
        _draft = State(initialValue: Edit(original))
    }

    private var view: PairedSnapshot? {
        scene == .active ? chat.verificationView(in: bookmark) : nil
    }

    var body: some View {
        NavigationView {
            Group {
                if let view, let saved = view.preferences {
                    editor(view, saved: saved)
                } else { Color.clear }
            }
            .navigationTitle("Preferências de contacto")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fechar") {
                        if draft.changed { discard = true } else { dismiss() }
                    }
                    .disabled(task != nil)
                }
            }
            .confirmationDialog("Guardar preferências?", isPresented: $discard, titleVisibility: .visible) {
                if let approved = chat.preferenceProfile(in: bookmark), view?.preferences == draft.original {
                    Button("Guardar e avisar o contacto") { save(approved) }
                }
                Button("Sair sem guardar", role: .destructive) { dismiss() }
                Button("Cancelar", role: .cancel) {}
            }
            .xauUnavailable($unavailable)
        }
        .navigationViewStyle(.stack)
        .privacySensitive()
        .interactiveDismissDisabled(draft.changed || task != nil)
        .onChange(of: view?.preferences != nil) { if !$0 { task?.cancel(); dismiss() } }
        .onDisappear { task?.cancel() }
    }

    private func editor(_ view: PairedSnapshot, saved: ContactPreferences) -> some View {
        let approval = chat.preferenceProfile(in: bookmark)
        let stale = draft.original != saved
        let enabled = approval != nil && !stale && task == nil
        return List {
            Section {
                Text(verbatim: view.contactName).font(.headline)
                if stale {
                    Text("As preferências mudaram. Repõe as opções antes de editar.")
                } else if view.profilePrivate {
                    Text("Não é possível enviar alterações de perfil a um contacto em modo incógnito.")
                } else if approval == nil {
                    Text("Aguarda a confirmação da ligação e a atualização do teu perfil.")
                }
            }
            feature("Mensagens temporárias", icon: "timer", saved: saved.timedMessages,
                    choices: Edit.toggles, selected: $draft.timedMessages, enabled: enabled)
            pending("Eliminação completa", icon: "trash")
            feature("Reações", icon: "face.smiling", saved: saved.reactions,
                    choices: Edit.asymmetric, selected: $draft.reactions, enabled: enabled)
            pending("Mensagens de voz", icon: "mic")
            pending("Chamadas", icon: "phone")
            Section {
                if let issue { Text(verbatim: issue).font(.footnote).foregroundStyle(.secondary) }
                Button("Repor") { draft = Edit(saved); issue = nil }
                    .disabled(task != nil || (!draft.changed && !stale))
                Button {
                    if let approval { save(approval) }
                } label: {
                    if task != nil { ProgressView() } else { Text("Guardar e avisar o contacto") }
                }
                .disabled(!enabled || !draft.changed || !chat.canSelectMessage)
                .accessibilityIdentifier("people.preferences.save")
            } footer: {
                if let approval {
                    Text(verbatim: "Ao guardar, envias as preferências a este contacto. " +
                         ProfilePublication.disclosure(for: approval, accepting: false))
                }
            }
        }
    }

    private func feature(_ title: LocalizedStringKey, icon: String, saved: ContactPreferences.Feature,
                         choices: [ContactPreferences.Choice], selected: Binding<ContactPreferences.Choice>,
                         enabled: Bool) -> some View {
        Section {
            Picker("Permites", selection: selected) {
                ForEach(choices) { option in Text(verbatim: option.label).tag(option) }
            }
            .disabled(!enabled)
            HStack {
                Text("O contacto permite")
                Spacer()
                Text(verbatim: saved.peer.label).foregroundColor(.secondary)
            }
        } header: {
            Label(title, systemImage: icon)
        } footer: {
            Text(verbatim: "Estado atual · " + saved.availability)
        }
    }

    private func pending(_ title: LocalizedStringKey, icon: String) -> some View {
        Button { unavailable = true } label: { Label(title, systemImage: icon) }
    }

    private func save(_ approved: [String: String]) {
        guard task == nil, view?.preferences == draft.original, draft.changed else { return }
        let edit = draft
        issue = nil
        task = Task { @MainActor in
            defer { task = nil }
            do {
                try await chat.savePreferences(edit, approved: approved, in: bookmark)
                if !Task.isCancelled, view != nil { dismiss() }
            } catch {
                guard !Task.isCancelled, view != nil else { return }
                issue = (error as? PairedFailure) == .uncertain
                    ? "Verifica as preferências antes de voltar a guardar."
                    : "Não foi possível guardar. Confirma o perfil e as preferências atuais."
            }
        }
    }
}
