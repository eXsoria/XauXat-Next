// XauXatHomeView.VaultEditor and AddGroupView, eXsoria/XauXat 141caa446.
// 2026-12-21 · local setup and tint picker. See Vault.md and LICENSE.reference.
import SwiftUI

let vaultNotice = "Demonstração de um cofre partilhado. Todos os participantes precisam de XauXat Plus. Apagar uma cópia local não remove as cópias dos outros membros."

enum VaultTint: String, CaseIterable {
    case blue, green, orange, purple, pink, teal

    var color: Color {
        switch self {
        case .blue: .blue
        case .green: .green
        case .orange: .orange
        case .purple: .purple
        case .pink: .pink
        case .teal: .teal
        }
    }

    var label: LocalizedStringKey {
        switch self {
        case .blue: "Azul"
        case .green: "Verde"
        case .orange: "Laranja"
        case .purple: "Roxo"
        case .pink: "Rosa"
        case .teal: "Verde-azulado"
        }
    }
}

struct VaultDraft: Identifiable {
    let id: String
    var name: String
    var tint: VaultTint
    let membership: DemoVault.Membership
    let existing: Bool

    init(name: String, membership: DemoVault.Membership = .local) {
        id = UUID().uuidString
        self.name = name
        tint = .blue
        self.membership = membership
        existing = false
    }

    init(folder: DemoThread) {
        id = folder.id
        name = folder.name
        tint = folder.vault.tint.flatMap(VaultTint.init(rawValue:)) ?? .blue
        membership = folder.vault.membership
        existing = true
    }
}

struct VaultEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: VaultDraft
    let save: (VaultDraft) -> Void

    init(draft: VaultDraft, save: @escaping (VaultDraft) -> Void) {
        _draft = State(initialValue: draft)
        self.save = save
    }

    private var name: String { draft.name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var title: LocalizedStringKey {
        if draft.existing { return "Editar cofre" }
        return draft.membership == .local ? "Adicionar cofre" : "Criar cofre partilhado"
    }

    var body: some View {
        NavigationView {
            XauXatSettingsPage {
                XauXatSettingsSection {
                    TextField("Nome do cofre", text: $draft.name)
                        .disableAutocorrection(true)
                        .onChange(of: draft.name) { draft.name = String($0.prefix(40)) }
                        .xauXatSettingsField()
                        .accessibilityIdentifier("xauxat.vault.name")
                    if draft.membership == .local {
                        XauXatSettingsDivider()
                        HStack {
                            Text("Cor do ícone")
                            Spacer()
                            Picker("Cor do ícone", selection: $draft.tint) {
                                ForEach(VaultTint.allCases, id: \.self) { choice in
                                    Label { Text(choice.label) } icon: {
                                        Image(systemName: "lock.square.fill").foregroundColor(choice.color)
                                    }
                                    .tag(choice)
                                }
                            }.pickerStyle(.menu).labelsHidden()
                        }
                        .xauXatSettingsField()
                    }
                }
                if draft.membership != .local { Text(vaultNotice).font(.footnote) }
                if !draft.existing {
                    Text("Usa um PIN fictício. O cofre só é criado depois de confirmares o PIN.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle(title)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    XauXatSettingsBackButton { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(draft.existing ? "Guardar" : "Continuar") {
                        draft.name = name
                        save(draft)
                    }
                    .disabled(name.isEmpty)
                    .accessibilityIdentifier("xauxat.vault.save")
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}
