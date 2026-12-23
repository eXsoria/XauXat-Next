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
                    Section {
                        TextField("Nome do grupo", text: $draft.name)
                            .accessibilityIdentifier("group.profile.name")
                        TextField("Descrição curta", text: $draft.shortDescription)
                            .accessibilityIdentifier("group.profile.description")
                    }
                    .disabled(!target.editable || saving)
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
        .toolbar {
            if target.editable {
                ToolbarItem(placement: .navigationBarTrailing) {
                    if saving { ProgressView() }
                    else { Button("Guardar", action: save).disabled(!maySave) }
                }
            }
        }
        .privacySensitive()
        .interactiveDismissDisabled(saving)
        .xauUnavailable($unavailable)
    }

    @ViewBuilder private var permissions: some View {
        Section {
            Button { unavailable = true } label: { Label("Quem pode convidar", systemImage: "person.badge.plus") }
        } header: { Text("Convites de grupo") }
        Section {
            if target.editable {
                Toggle(isOn: $draft.membersCanSend) {
                    Label("Enviar mensagens", systemImage: draft.membersCanSend ? "paperplane.fill" : "paperplane")
                }
                .disabled(saving)
                .accessibilityIdentifier("group.preferences.post")
            } else {
                HStack {
                    Label("Enviar mensagens", systemImage: "paperplane")
                    Spacer()
                    Text(draft.membersCanSend ? "Sim" : "Não").foregroundStyle(.secondary)
                }
            }
        } footer: {
            Text(draft.membersCanSend ? "Os membros podem enviar mensagens para este grupo." :
                    "Só os administradores podem enviar mensagens para este grupo.")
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
