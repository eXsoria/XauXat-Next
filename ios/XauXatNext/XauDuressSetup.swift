import SwiftUI

// XauXat 370, PrivacySettings.selfDestructPasscodeAlert and LocalAuthView.
// Only an explicit confirmation in this settings sheet may arm the PIN.
@MainActor
struct XauDuressSetup: View {
    enum Mode: String, Identifiable {
        case enable, change, disable
        var id: String { rawValue }
        var title: LocalizedStringKey {
            switch self {
            case .enable: return "Ativar PIN de coação"
            case .change: return "Alterar PIN de coação"
            case .disable: return "Desativar PIN de coação"
            }
        }
    }

    @ObservedObject var profile: XauProfile
    let owner: UUID
    let mode: Mode
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @State private var main = ""
    @State private var alternate = ""
    @State private var code = ""
    @State private var confirmation = ""
    @State private var acknowledged = false
    @State private var confirming = false
    @State private var issue: String?
    @State private var work: Task<Void, Never>?

    private var arming: Bool { mode != .disable }
    private var available: Bool {
        profile.slotID == owner && profile.name != nil && !profile.isAlternate &&
            profile.duressEnabled == (mode != .enable) && scene == .active
    }
    private var ready: Bool {
        available && !profile.busy && !profile.pinStatus.blocked && work == nil && main.count == 6 &&
        (!arming || (acknowledged && alternate.count == 6 && code.count == 6 && code == confirmation &&
                     code != main && code != alternate))
    }

    var body: some View {
        NavigationView {
            Form {
                if arming {
                    Section {
                        Text("Ao introduzires este PIN no desbloqueio da app, a conta principal deste iPhone é eliminada sem nova confirmação. A ação é irreversível.")
                            .fontWeight(.semibold)
                        Text("Inclui todas as identidades principais, conversas, ficheiros e cofres locais. Os outros participantes e eventuais cópias externas mantêm os dados que já têm.")
                        Text("O disfarce atual passa a ser a conta principal com os seus dados. Este PIN passa a ser o PIN da aplicação. O PIN de disfarce abre um perfil vazio. A função desliga-se depois de usada.")
                        Text("As chaves são retiradas do Porta-chaves. Se houver uma interrupção, a remoção local prossegue no próximo desbloqueio válido. Não há garantia de apagamento físico.")
                    } header: { Text("Não uses este PIN para testar") }
                    Section {
                        Text("Nas identidades da conta principal, torna visíveis os perfis protegidos e desliga as notificações e a partilha de outras apps.")
                        Text("Enquanto a opção estiver ativa, não podes transferir a conta, mudar os outros PINs, pausar o disfarce, criar ou proteger identidades principais nem voltar a ligar esses serviços. Podes desativá-la aqui com o PIN principal.")
                    } header: { Text("Antes de ativar") }
                }
                Section {
                    field("PIN da aplicação", $main, "primary")
                    if arming {
                        field("PIN de disfarce", $alternate, "alternate")
                        field("Novo PIN de coação", $code, "new")
                        field("Repete o novo PIN de coação", $confirmation, "repeat")
                        if code.count == 6 && (code == main || code == alternate) {
                            Text("Escolhe um PIN diferente dos outros dois.").foregroundColor(.red)
                        } else if confirmation.count == 6 && confirmation != code {
                            Text("Os PINs de coação não coincidem.").foregroundColor(.red)
                        }
                    } else {
                        Text("O PIN de coação deixará de funcionar. As duas contas e os respetivos PINs são preservados.")
                    }
                } header: { Text("Confirma os teus PINs") }
                Section {
                    if arming {
                        Toggle("Compreendo que a introdução deste PIN ao desbloquear a aplicação apaga a conta principal sem aviso.",
                               isOn: $acknowledged)
                            .accessibilityIdentifier("duress.acknowledge")
                    }
                    if let message = issue ?? profile.pinStatus.message {
                        Text(verbatim: message).font(.footnote).foregroundColor(.red)
                    }
                    if work != nil {
                        ProgressView()
                    } else {
                        XauXatPrimaryButton(label: mode.title, enabled: ready) { confirming = true }
                            .accessibilityIdentifier("duress.submit")
                    }
                }
            }
            .disabled(work != nil || profile.busy)
            .navigationTitle(mode.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }.disabled(work != nil)
                }
            }
            .alert(mode.title, isPresented: $confirming) {
                Button("Cancelar", role: .cancel) {}
                Button(mode.title, role: arming ? .destructive : nil, action: submit)
            } message: {
                Text(arming ? "A configuração preserva as duas contas. A próxima utilização deste PIN no desbloqueio elimina a conta principal sem confirmação."
                            : "As contas e as mensagens mantêm-se. Esta opção ficará desligada.")
            }
        }
        .navigationViewStyle(.stack)
        .privacySensitive()
        .interactiveDismissDisabled(work != nil)
        .task(id: !profile.busy && profile.pinStatus.blocked) {
            if available && !profile.busy && profile.pinStatus.blocked { await profile.watchPIN() }
        }
        .onChange(of: profile.slotID) { _ in clear(); dismiss() }
        .onChange(of: scene) { if $0 != .active { clear(); dismiss() } }
        .onDisappear { clear() }
    }

    private func field(_ title: LocalizedStringKey, _ binding: Binding<String>, _ id: String) -> some View {
        SecureField(title, text: Binding(get: { binding.wrappedValue }, set: { input in
            binding.wrappedValue = String(input.filter { $0.isASCII && $0.isNumber }.prefix(6))
            issue = nil
            acknowledged = false
        }))
        .keyboardType(.numberPad)
        .disabled(profile.pinStatus.blocked)
        .accessibilityIdentifier("duress." + id)
    }

    private func submit() {
        guard ready else { return }
        let accepted = !arming || acknowledged
        let first = main, other = alternate, requested = arming ? code : nil, repeated = confirmation
        clear()
        work = Task { @MainActor in
            defer { work = nil }
            guard available && !Task.isCancelled else { return }
            let problem = await profile.setDuress(owner: owner, primary: first, alternate: other,
                                                   code: requested, confirmation: repeated, acknowledged: accepted)
            guard !Task.isCancelled, scene == .active, owner == profile.slotID else { return }
            if let problem { issue = problem == profile.pinStatus.message ? nil : problem }
            else { dismiss() }
        }
    }

    private func clear() {
        work?.cancel()
        main = ""
        alternate = ""
        code = ""
        confirmation = ""
        acknowledged = false
        confirming = false
        issue = nil
    }
}
