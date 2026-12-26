import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct XauReceiveTransfer: View {
    @ObservedObject var profile: XauProfile
    let cancel: () -> Void
    @Environment(\.scenePhase) private var scene
    @State private var code: XauTransferCode?
    @State private var symbol: CGImage?
    @State private var manual = false
    @State private var picking = false
    @State private var file: URL?
    @State private var pin = ""
    @State private var issue: String?
    @State private var retry = 0
    @State private var work: Task<Void, Never>?

    private var pending: Bool { profile.transferPending }
    private var active: Bool { scene == .active && profile.stage == .create }
    private var showCode: Bool { active && !pending && file == nil }
    private var ready: Bool {
        active && (file != nil || pending) && pin.count == 6 && !profile.busy && work == nil
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                if !pending {
                    HStack {
                        Button("Voltar") {
                            guard work == nil, !profile.busy, !pending else { return }
                            if file != nil { file = nil; pin = ""; issue = nil }
                            else { cancel() }
                        }
                        .disabled(work != nil || profile.busy)
                        Spacer()
                    }
                }
                Text(pending ? "Retomar transferência" : "Transferir de outro iPhone")
                    .font(.title2.bold())
                if showCode {
                    destination
                } else if active {
                    restore
                }
                if let issue {
                    Text(verbatim: issue).foregroundColor(.red).font(.footnote)
                    if showCode && code == nil {
                        Button("Tentar novamente") { retry += 1 }
                    }
                }
            }
            .padding(22)
            .multilineTextAlignment(.center)
        }
        .privacySensitive()
        .task(id: showCode ? retry : nil) {
            guard showCode else { return }
            await load()
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.data]) { result in
            guard profile.stage == .create, !pending, work == nil else { return }
            switch result {
            case .success(let url):
                file = url
                issue = nil
                clearSecret()
            case .failure:
                issue = "Não foi possível abrir o ficheiro. Escolhe a cópia guardada no outro iPhone."
            }
        }
        .onChange(of: scene) { phase in
            if phase != .active { clearSecret() }
            if phase == .background { work?.cancel() }
        }
        .onDisappear {
            work?.cancel()
            file = nil
            clearSecret()
        }
    }

    @ViewBuilder private var destination: some View {
        Text("Esta instalação já tinha um código de transferência. Se o iPhone antigo já gerou a cópia cifrada, escolhe-a aqui para terminar.")
        if let code {
            if let symbol, !manual {
                Image(decorative: symbol, scale: 1)
                    .interpolation(.none).resizable().scaledToFit()
                    .frame(maxWidth: 216)
                    .accessibilityLabel("Código QR de transferência")
                Text(verbatim: code.check).font(.body.monospaced().bold())
            } else {
                Text(verbatim: code.lines).font(.title2.monospaced())
            }
            if symbol != nil {
                Button(manual ? "Ver QR" : "Ver código para introduzir à mão") { manual.toggle() }
            }
            Text("O código é secreto. Mantém a aplicação instalada e não cries outra conta antes de terminar. Guarda a cópia que vais receber em Ficheiros.")
                .font(.footnote).foregroundColor(.secondary)
            XauXatPrimaryButton(label: "Escolher cópia cifrada", enabled: active) { picking = true }
                .accessibilityIdentifier("transfer.choose")
        } else if issue == nil { ProgressView() }
    }

    @ViewBuilder private var restore: some View {
        Image(systemName: "lock.doc").font(.largeTitle)
        if pending {
            Text("A cópia já está neste iPhone. Introduz o PIN da conta principal para concluir a transferência.")
        } else {
            Text("Introduz o PIN que usavas no iPhone antigo. A conta só fica disponível depois de todos os dados serem guardados.")
        }
        XauTransferPIN(pin: $pin)
            .disabled(work != nil || profile.busy)
            .onChange(of: pin) { if !$0.isEmpty { issue = nil } }
        if work != nil {
            ProgressView("A restaurar os dados…")
        } else {
            XauXatPrimaryButton(label: pending ? "Retomar" : "Restaurar conta", enabled: ready, action: submit)
                .accessibilityIdentifier("transfer.restore")
        }
        Text("No primeiro acesso, confirma o teu PIN e as condições dos servidores. Podes voltar a configurar a biometria e as notificações nas Definições.")
            .font(.footnote).foregroundColor(.secondary)
    }

    private func load() async {
        issue = nil
        do {
            let number = XauTransferCode(try await profile.transferCode())
            let image = await Task.detached(priority: .userInitiated) { XauInviteQR.render(number.symbol) }.value
            guard showCode, !Task.isCancelled else { return }
            code = number
            symbol = image
        } catch {
            if showCode && !Task.isCancelled { issue = xauTransferFailure(error) }
        }
    }

    private func submit() {
        guard ready else { return }
        let password = pin
        let input = pending ? nil : file
        pin = ""
        issue = nil
        work = Task { @MainActor in
            defer { work = nil }
            do { try await profile.restoreTransfer(from: input, pin: password) }
            catch {
                if active && !Task.isCancelled { issue = xauTransferFailure(error) }
            }
        }
    }

    private func clearSecret() {
        code = nil
        symbol = nil
        manual = false
        pin = ""
    }
}

@MainActor
struct XauSavedTransfer: View {
    @ObservedObject var profile: XauProfile
    let receipt: XauBackupReceipt
    @Environment(\.scenePhase) private var scene
    @State private var output: TransferFile?
    @State private var notice: String?
    @State private var preparing = false

    private struct TransferFile: Identifiable {
        let id = UUID()
        let url: URL
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                Image(systemName: "lock.doc").font(.largeTitle)
                Text("Cópia cifrada pronta").font(.title2.bold())
                Text("A conta principal está desativada neste iPhone. Guarda a cópia em Ficheiros e leva-a para o iPhone que gerou o código.")
                Text("No novo iPhone, toca em «Escolher cópia cifrada» e introduz o teu PIN.")
                if let notice { Text(verbatim: notice).font(.footnote).foregroundColor(.secondary) }
                if preparing { ProgressView() }
                XauXatPrimaryButton(label: "Guardar em Ficheiros", enabled: !preparing && scene == .active,
                                    action: save)
                    .accessibilityIdentifier("transfer.export")
                Button("Bloquear") { profile.lock(automatic: false) }
                Text("Se a entrega falhar, volta a introduzir o PIN neste iPhone para guardar a mesma cópia. Não desinstales a app até confirmares o restauro.")
                    .font(.footnote).foregroundColor(.secondary)
            }
            .padding(24)
            .multilineTextAlignment(.center)
        }
        .privacySensitive()
        .sheet(item: $output) { item in
            TransferExporter(url: item.url) { saved in
                output = nil
                notice = saved ? "Ficheiro guardado. Confirma o restauro no novo iPhone."
                               : "Podes guardar a cópia novamente."
            }
        }
    }

    private func save() {
        guard !preparing, output == nil, scene == .active, profile.savedTransfer == receipt else { return }
        let generation = profile.identityGeneration
        preparing = true
        notice = nil
        Task { @MainActor in
            defer { preparing = false }
            do {
                let url = try await Task.detached(priority: .userInitiated) { [receipt] in
                    try XauBackupDisk().archive(receipt)
                }.value
                guard scene == .active, profile.identityGeneration == generation,
                      profile.savedTransfer == receipt else { return }
                output = TransferFile(url: url)
            } catch { notice = xauTransferFailure(error) }
        }
    }
}

struct TransferExporter: UIViewControllerRepresentable {
    let url: URL
    let finish: (Bool) -> Void

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        var finish: ((Bool) -> Void)?
        init(_ finish: @escaping (Bool) -> Void) { self.finish = finish }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            finish?(!urls.isEmpty)
            finish = nil
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            finish?(false)
            finish = nil
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(finish) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}
    static func dismantleUIViewController(_ controller: UIDocumentPickerViewController, coordinator: Coordinator) {
        coordinator.finish = nil
        controller.delegate = nil
    }
}
