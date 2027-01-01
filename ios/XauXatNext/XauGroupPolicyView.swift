// Adapted from GroupProfileView, GroupWelcomeView and GroupPreferencesView
// in XauXat 370. SimpleX Chat contributors. See NOTICE.md and LICENSE.reference.
import SwiftUI

@MainActor
struct XauGroupPolicyView: View {
    enum Page: String {
        case profile = "Perfil do grupo"
        case welcome = "Mensagem de boas-vindas"
        case permissions = "Preferências do grupo"
    }

    @FocusState private var focusDisplayName: Bool
    private let page: Page
    @State private var target: GroupResponse.PolicySelection
    @ObservedObject private var groups: XauGroups
    @ObservedObject private var profile: XauProfile
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @State private var draft: GroupResponse.Policy
    @State private var problem: String?
    @State private var saving = false
    @State private var unavailable = false
    @State private var showSaveDialogue = false

    private var needsSavePrompt: Bool {
        page == .permissions && current && target.editable && draft != target.original
    }

    init(_ page: Page, target: GroupResponse.PolicySelection, groups: XauGroups, profile: XauProfile) {
        self.page = page
        _target = State(initialValue: target)
        self.groups = groups
        self.profile = profile
        _draft = State(initialValue: target.original)
    }

    private var current: Bool {
        scene == .active && target.account == profile.slotID && target.account == groups.owner &&
        target.room == groups.selected && target == groups.policy && !groups.failed
    }

    private var maySave: Bool {
        current && !groups.busy && !saving && target.editable && draft.validation == nil && draft != target.original
    }

    var body: some View {
        XauXatSettingsList {
            if current {
                switch page {
                case .profile:
                    profileEditor
                case .welcome:
                    Section {
                        if target.editable {
                            TextEditor(text: $draft.welcome)
                                .frame(minHeight: 180)
                                .disabled(saving)
                                .accessibilityIdentifier("group.profile.welcome")
                        } else {
                            Text(verbatim: draft.welcome).textSelection(.enabled)
                        }
                    } footer: {
                        Text("Os membros podem consultar esta mensagem na informação do grupo.")
                    }
                case .permissions:
                    permissions
                }
                if let issue = problem ?? draft.validation {
                    Text(verbatim: issue).foregroundStyle(.red).font(.footnote)
                }
                if !target.editable && groups.room(target.room)?.role == "owner" {
                    Text("Conclui as alterações pendentes do grupo para poderes editar.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } else if scene == .active && !saving {
                Text("A informação do grupo mudou. Volta a abrir esta página.")
            }
        }
        .navigationTitle(page.rawValue)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(needsSavePrompt || saving)
        .toolbar {
            if needsSavePrompt {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button { showSaveDialogue = true } label: {
                        Label("Voltar", systemImage: "chevron.left")
                    }
                    .disabled(saving)
                }
            }
            if target.editable {
                ToolbarItem(placement: .navigationBarTrailing) {
                    if saving { ProgressView() }
                    else if page == .welcome { Button("Guardar", action: save).disabled(!maySave) }
                }
            }
        }
        .confirmationDialog("Guardar preferências?", isPresented: $showSaveDialogue) {
            Button("Guardar e notificar os membros", action: save).disabled(!maySave)
            Button("Sair sem guardar") {
                draft = target.original
                dismiss()
            }
        }
        .privacySensitive()
        .interactiveDismissDisabled(saving || needsSavePrompt)
        .xauUnavailable($unavailable)
    }

    // GroupProfileView.swift, eXsoria/XauXat 8d263036. AGPL-3.0-only.
    @ViewBuilder private var profileEditor: some View {
        Image(systemName: "person.2.circle.fill")
            .resizable().scaledToFit()
            .frame(width: 160, height: 160)
            .foregroundColor(Color(uiColor: .tertiarySystemFill))
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.top, focusDisplayName ? 0 : 16)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .accessibilityHidden(true)
        Section {
            HStack {
                TextField("Nome do grupo", text: $draft.name)
                    .focused($focusDisplayName)
                    .accessibilityIdentifier("group.profile.name")
                if GroupResponse.cleanName(draft.name) == nil {
                    Image(systemName: "exclamationmark.circle").foregroundColor(.red)
                        .accessibilityLabel("Nome inválido")
                }
            }
            HStack {
                TextField("Descrição curta", text: $draft.shortDescription)
                    .accessibilityIdentifier("group.profile.description")
                if draft.shortDescription.unicodeScalars.count > 160 {
                    Image(systemName: "exclamationmark.circle").foregroundColor(.red)
                        .accessibilityLabel("Descrição demasiado longa")
                }
            }
        } footer: {
            Text("Os membros do grupo podem consultar o nome e a descrição.")
        }
        .disabled(!target.editable || saving)

        if target.editable {
            Section {
                Button("Repor") {
                    draft = target.original
                    problem = nil
                }
                .disabled(saving || draft == target.original)
                Button("Guardar perfil do grupo", action: save)
                    .disabled(!maySave)
                    .accessibilityIdentifier("group.profile.save")
            }
        }
    }

    @ViewBuilder private var permissions: some View {
        Section {
            Button { unavailable = true } label: { Label("Quem pode convidar", systemImage: "person.badge.plus") }
        } header: { Text("Convites de grupo") }
        sendMessagesSection
        if target.editable {
            Section {
                Button("Repor") { draft = target.original }
                    .disabled(saving || draft == target.original)
                Button("Guardar e notificar os membros", action: save)
                    .disabled(!maySave)
                    .accessibilityIdentifier("group.preferences.save")
            }
        }
    }

    // GroupPreferencesView.swift · eXsoria/XauXat 8d263036, AGPL-3.0-only.
    private var sendMessagesSection: some View {
        let enabled = draft.membersCanSend
        return Section {
            HStack {
                Image(systemName: enabled ? "paperplane.fill" : "paperplane")
                    .foregroundColor(enabled ? .green : .secondary)
                    .frame(width: 24)
                if target.editable {
                    Toggle("Enviar mensagens", isOn: $draft.membersCanSend)
                        .disabled(saving)
                        .accessibilityIdentifier("group.preferences.post")
                } else {
                    LabeledContent("Enviar mensagens", value: enabled ? "Sim" : "Não")
                }
            }
        } footer: {
            if enabled {
                Text("Os membros podem enviar mensagens para este grupo.")
            } else {
                Text("Só os administradores podem enviar mensagens para este grupo.")
            }
        }
    }

    private func save() {
        guard maySave else { return }
        let choice = draft
        problem = nil
        saving = true
        Task { @MainActor in
            defer { saving = false }
            do {
                try await groups.updatePolicy(target, draft: choice)
                if scene == .active && groups.owner == target.account && groups.selected == target.room { dismiss() }
            } catch PairedFailure.uncertain {
                problem = "A confirmação ficou pendente. Volta a abrir o grupo antes de repetir."
            } catch {
                problem = "Não foi possível guardar. Confirma o estado do grupo e tenta novamente."
            }
        }
    }
}
