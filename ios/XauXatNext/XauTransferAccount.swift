import AVFoundation
import CryptoKit
import SwiftUI

/// The check digits are only for transcription. The receiver's random
/// Keychain code and the authenticated file are still required to import.
struct XauTransferCode: Sendable {
    let code: UUID
    let value: String
    var check: String { String(value.suffix(8)) }
    var symbol: String { "XAU-NEXT-V1/" + value }
    var lines: String {
        stride(from: 0, to: value.count, by: 8)
            .map { String(value.dropFirst($0).prefix(8)) }.joined(separator: "\n")
    }

    init(_ code: UUID) {
        self.code = code
        let text = code.uuidString.replacingOccurrences(of: "-", with: "")
        let check = SHA256.hash(data: Data(text.utf8)).prefix(4).map { String(format: "%02X", $0) }.joined()
        value = text + check
    }

    init?(_ raw: String) {
        guard raw.utf8.count <= 80, raw.utf8.allSatisfy({ $0 < 128 }) else { return nil }
        let text = raw.uppercased().filter { !$0.isWhitespace && $0 != "-" }
        guard text.count == 40, text.allSatisfy(\.isHexDigit) else { return nil }
        var id = String(text.prefix(32))
        for index in [20, 16, 12, 8] { id.insert("-", at: id.index(id.startIndex, offsetBy: index)) }
        guard let code = UUID(uuidString: id) else { return nil }
        self.init(code)
        guard value == text else { return nil }
    }
}

func xauTransferFailure(_ error: Error) -> String {
    if let denial = error as? XauTransferDenial { return denial.status.message ?? "Confirma o PIN." }
    switch error as? XauBackupIssue {
    case .tooLarge: return "O conjunto de dados ultrapassa o limite desta versão de 64 MiB ou 4096 registos."
    case .invalid: return "Verifica se o ficheiro está intacto e se foi criado para este iPhone."
    case .incomplete: return "Faltam dados ou há ficheiros indisponíveis. Verifica a cópia e tenta novamente."
    case .space: return "Liberta espaço neste iPhone e tenta novamente."
    case .occupied: return "Já há dados neste iPhone. A transferência não substitui dados existentes."
    case .protected: return "Torna visíveis todos os perfis protegidos antes de transferir a conta."
    case .pause: return "Reativa o perfil de disfarce antes de transferir a conta."
    case .services: return "Desliga as notificações e a partilha de outras apps em todas as identidades."
    case .unsupported: return "Há registos que esta versão não consegue transferir em segurança."
    case .interrupted: return "A operação foi interrompida. Aguarda alguns segundos e volta a tentar."
    default: return "Não foi possível concluir a operação. Confirma o acesso aos dados e tenta novamente."
    }
}

struct XauTransferPIN: View {
    @Binding var pin: String
    var body: some View {
        SecureField("PIN da aplicação", text: Binding(get: { pin }, set: { input in
            pin = String(input.filter { $0.isASCII && $0.isNumber }.prefix(6))
        }))
        .keyboardType(.numberPad)
        .frame(minHeight: 44)
        .accessibilityIdentifier("transfer.pin")
    }
}

@MainActor
struct XauTransferAccount: View {
    @ObservedObject var profile: XauProfile
    @ObservedObject var directory: XauConversations
    let owner: UUID
    @Environment(\.scenePhase) private var scene
    @State private var entered = ""
    @State private var pin = ""
    @State private var scanning = false
    @State private var confirm = false
    @State private var issue: String?
    @State private var work: Task<Void, Never>?

    private var active: Bool {
        profile.allowsExternalInbox && profile.slotID == owner && scene == .active
    }

    private var ready: Bool {
        active && work == nil && !profile.busy && !profile.alternatePaused && !profile.pinStatus.blocked &&
            pin.count == 6 && XauTransferCode(entered) != nil
    }

    var body: some View {
        Form {
            Section {
                Text("No outro iPhone, abre o XauXat Next pela primeira vez e escolhe «Transferir de outro iPhone».")
                Button { scanning = true } label: { Label("Ler código QR", systemImage: "qrcode.viewfinder") }
                    .accessibilityIdentifier("transfer.scan")
                if let code = XauTransferCode(entered) {
                    Text("Confirma que o outro iPhone mostra o mesmo final.")
                    Text(verbatim: code.check).font(.body.monospaced().bold())
                    Button("Limpar código") { entered = ""; pin = "" }
                } else {
                    SecureField("Ou introduz o código à mão", text: $entered)
                        .autocorrectionDisabled().textInputAutocapitalization(.characters)
                        .keyboardType(.asciiCapable)
                        .onChange(of: entered) { if $0.count > 80 { entered = String($0.prefix(80)) } }
                    if entered.filter(\.isHexDigit).count >= 40 {
                        Text("Confirma os 5 grupos de 8 caracteres.").foregroundColor(.secondary)
                    }
                }
            } header: { Text("Novo iPhone") } footer: {
                Text("Usa apenas o código do teu próprio iPhone novo. Mantém a aplicação instalada nos dois dispositivos até terminares.")
            }
            Section {
                Text("Vão todas as identidades visíveis da conta principal, as conversas, grupos, cofres e os ficheiros já guardados.")
                if profile.hasAlternate {
                    Text("O perfil de disfarce e os dados dele ficam neste iPhone e continuam acessíveis com o respetivo PIN.")
                }
                Text("No fim, a conta principal deixa de receber e enviar neste iPhone. Os dados ficam guardados. O PIN principal só permite voltar a guardar a mesma cópia cifrada.")
                XauTransferPIN(pin: $pin).disabled(profile.pinStatus.blocked)
                if let text = issue ?? profile.pinStatus.message {
                    Text(verbatim: text).font(.footnote).foregroundColor(.red)
                }
                if profile.alternatePaused {
                    Text("Reativa o perfil de disfarce antes de transferir.").foregroundColor(.secondary)
                }
                if work != nil {
                    ProgressView("A preparar a cópia…")
                } else {
                    XauXatPrimaryButton(label: "Preparar transferência", enabled: ready) { confirm = true }
                        .accessibilityIdentifier("transfer.prepare")
                }
            } header: { Text("Neste iPhone") } footer: {
                Text("É preciso voltar a configurar a biometria, os servidores de chamadas personalizados e as notificações no destino.")
            }
        }
        .disabled(work != nil || profile.busy)
        .privacySensitive()
        .navigationBarHidden(false)
        .navigationTitle("Transferir conta")
        .navigationBarBackButtonHidden(work != nil)
        .task(id: active && !profile.busy && profile.pinStatus.blocked) {
            if active && !profile.busy && profile.pinStatus.blocked { await profile.watchPIN() }
        }
        .onChange(of: pin) { if !$0.isEmpty { issue = nil } }
        .onChange(of: scene) { if $0 != .active { clear() } }
        .onDisappear { clear() }
        .sheet(isPresented: $scanning) {
            XauTransferScanner { text in
                guard scanning, active, work == nil else { return }
                entered = text
                issue = nil
                scanning = false
            }
        }
        .alert("Desativar a conta principal neste iPhone?", isPresented: $confirm) {
            Button("Cancelar", role: .cancel) {}
            Button("Transferir", role: .destructive, action: submit)
        } message: {
            Text("A desativação é definitiva assim que a cópia estiver pronta. Só o iPhone que gerou o código pode concluir a transferência. A seguir, guarda e leva o ficheiro para esse iPhone.")
        }
    }

    private func submit() {
        guard ready, let target = XauTransferCode(entered) else { return }
        let password = pin
        pin = ""
        issue = nil
        work = Task { @MainActor in
            defer { work = nil }
            do { try await profile.transfer(owner: owner, pin: password, code: target.code, directory: directory) }
            catch {
                if active && !Task.isCancelled {
                    issue = error is XauTransferDenial ? nil : xauTransferFailure(error)
                }
            }
        }
    }

    private func clear() {
        work?.cancel()
        confirm = false
        pin = ""
        entered = ""
        issue = nil
    }
}

/// Read the secret directly from the other screen. Never open Messages,
/// the photo library or the system clipboard for a transfer code.
@MainActor
private struct XauTransferScanner: View {
    let receive: (String) -> Void
    @Environment(\.scenePhase) private var scene
    @Environment(\.dismiss) private var dismiss
    @State private var permission = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var failed = false

    var body: some View {
        NavigationView {
            VStack(spacing: 24) {
                Text("Lê o código de transferência do teu novo iPhone.")
                if failed {
                    Text("Não foi possível ler o código.").foregroundColor(.secondary)
                    Button("Tentar novamente") { failed = false }
                } else if permission == .authorized && scene == .active {
                    Color.clear.aspectRatio(1, contentMode: .fit)
                        .overlay {
                            XauInviteCamera(purpose: .transfer) { result in
                                guard scene == .active else { return }
                                guard case let .success(text) = result, XauTransferCode(text) != nil else {
                                    failed = true
                                    return
                                }
                                receive(text)
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                } else if permission == .denied || permission == .restricted {
                    Text("Sem acesso à câmara. Podes introduzir o código à mão.").foregroundColor(.secondary)
                } else { ProgressView() }
            }
            .padding()
            .multilineTextAlignment(.center)
            .navigationTitle("Ler código QR")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } } }
        }
        .navigationViewStyle(.stack)
        .privacySensitive()
        .task {
            if permission == .notDetermined { _ = await AVCaptureDevice.requestAccess(for: .video) }
            permission = AVCaptureDevice.authorizationStatus(for: .video)
        }
    }
}
