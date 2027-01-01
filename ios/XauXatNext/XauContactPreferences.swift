// UI from eXsoria/XauXat 8d263036, Chat/ContactPreferencesView.swift. AGPL-3.0, see ios/NOTICE.md.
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
                    Button("Guardar e notificar contacto") { save(approved) }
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
        return XauXatSettingsList {
            if stale || view.profilePrivate || approval == nil {
                if stale {
                    Text("As preferências mudaram. Repõe as opções antes de editar.")
                } else if view.profilePrivate {
                    Text("Não é possível enviar alterações de perfil a um contacto em modo incógnito.")
                } else if approval == nil {
                    Text("Aguarda a confirmação da ligação e a atualização do teu perfil.")
                }
            }
            feature("Mensagens temporárias", icon: "timer", saved: saved.timedMessages,
                    choices: Edit.toggles, selected: $draft.timedMessages, enabled: enabled, timed: true)
            if let value = saved.fullDelete {
                feature("Eliminação completa", icon: "trash.fill", saved: value, choices: Edit.asymmetric,
                        selected: $draft.fullDelete, enabled: enabled, defaultOff: true)
            } else { pending("Eliminação completa", icon: "trash.fill") }
            feature("Reações", icon: "face.smiling.fill", saved: saved.reactions,
                    choices: Edit.asymmetric, selected: $draft.reactions, enabled: enabled)
            if let value = saved.voice {
                feature("Mensagens de voz", icon: "mic.fill", saved: value, choices: Edit.asymmetric,
                        selected: $draft.voice, enabled: enabled)
            } else { pending("Mensagens de voz", icon: "mic.fill") }
            if let value = saved.calls {
                feature("Chamadas", icon: "phone.fill", saved: value, choices: Edit.asymmetric,
                        selected: $draft.calls, enabled: enabled)
            } else { pending("Chamadas", icon: "phone.fill") }
            Section {
                if let issue { Text(verbatim: issue).font(.footnote).foregroundStyle(.secondary) }
                Button("Repor") { draft = Edit(saved); issue = nil }
                    .disabled(task != nil || (!draft.changed && !stale))
                Button {
                    if let approval { save(approval) }
                } label: {
                    if task != nil { ProgressView() } else { Text("Guardar e notificar contacto") }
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
                         enabled: Bool, defaultOff: Bool = false, timed: Bool = false) -> some View {
        Section {
            if timed {
                Toggle("Tu permites", isOn: Binding(
                    get: { selected.wrappedValue == .yes || selected.wrappedValue == .inherited },
                    set: { selected.wrappedValue = $0 ? .yes : .no }
                ))
                .disabled(!enabled)
                if selected.wrappedValue != .inherited {
                    Button("Usar predefinição") { selected.wrappedValue = .inherited }
                        .disabled(!enabled)
                }
            } else {
                Picker("Tu permites", selection: selected) {
                    ForEach(choices) { option in
                        Text(verbatim: defaultOff && option == .inherited ? "Predefinição (Não)" : option.label)
                            .tag(option)
                    }
                }
                .frame(height: 36)
                .disabled(!enabled)
            }
            HStack {
                Text("O contacto permite")
                Spacer()
                Text(verbatim: saved.peer.label).foregroundColor(.secondary)
            }
        } header: {
            HStack {
                Image(systemName: icon)
                    .foregroundColor(saved.forUser ? .green : saved.forContact ? .yellow : .red)
                Text(title)
            }
            .foregroundColor(.secondary)
        } footer: {
            Text(verbatim: "Estado atual · " + saved.availability)
            if defaultOff {
                Text("A eliminação completa permite ao autor apagar a sua mensagem em ambos os dispositivos. O contacto pode já ter guardado uma cópia.")
            }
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
