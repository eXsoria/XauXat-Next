// UI from eXsoria/XauXat 8d263036, Chat/VerifyCodeView.swift and NewChat/QRCode.swift. AGPL-3.0, see ios/NOTICE.md.
// Adapted from the 0.0.1 VerifyCodeView by Evgeny, © 2022 SimpleX Chat.
// The comparison belongs to the current authorized conversation only.
// See ios/NOTICE.md for provenance and license.
import SwiftUI

struct XauVerifyCode: View {
    @ObservedObject var chat: PairedConversation
    let bookmark: ConversationBookmark
    @Environment(\.scenePhase) private var scene
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var code: ContactVerification?
    @State private var symbol: CGImage?
    @State private var scan = false
    @State private var scanned: String?
    @State private var share: MessageShare?
    @State private var loadFailed = false
    @State private var issue: ContactVerification.Issue?
    @State private var work: Task<Void, Never>?
    @State private var revision = UUID()

    private var palette: XauXatPalette { XauXatPalette(scheme) }
    private var live: PairedSnapshot? {
        guard scene == .active else { return nil }
        return chat.verificationView(in: bookmark)
    }

    var body: some View {
        NavigationView {
            Group {
                if let snapshot = live {
                    if let code {
                        comparison(snapshot, code)
                    } else if loadFailed {
                        VStack(spacing: 16) {
                            Text("Não foi possível obter o código de segurança.")
                            Button("Tentar novamente") { revision = UUID() }
                        }.multilineTextAlignment(.center).padding()
                    } else {
                        ProgressView("A obter código…")
                    }
                } else {
                    palette.background.ignoresSafeArea()
                }
            }
            .navigationTitle("Código de segurança")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fechar") { dismiss() }.disabled(work != nil)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    if code != nil, live != nil {
                        Button(action: shareCode) { Image(systemName: "square.and.arrow.up") }
                            .disabled(work != nil)
                            .accessibilityLabel("Partilhar código")
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
        .privacySensitive()
        .interactiveDismissDisabled(work != nil)
        .task(id: revision) { await load() }
        .sheet(isPresented: $scan, onDismiss: finishScan) { scanner }
        .sheet(item: Binding(get: { share }, set: { if $0 == nil { cancelShare() } })) { request in
            MessageShareSheet(request: request).privacySensitive()
        }
        .alert(issue == .mismatch ? "Código de segurança incorreto" : "Não foi possível verificar o contacto",
               isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(issue == .mismatch
                 ? "Os códigos não coincidem. Confirma com o teu contacto se estão a comparar a mesma conversa."
                 : "Volta a abrir o código e tenta novamente.")
        }
        .onChange(of: live != nil) { available in
            if !available { clear(); dismiss() }
        }
        .onDisappear { clear() }
    }

    private func comparison(_ snapshot: PairedSnapshot, _ value: ContactVerification) -> some View {
        List {
            Section {
                if let symbol {
                    // Same 63% small-QR layout. Keep the Next symbol unobstructed.
                    Color.clear.aspectRatio(1 / 0.63, contentMode: .fit)
                        .overlay {
                            Image(decorative: symbol, scale: 1)
                                .interpolation(.none).resizable().scaledToFit()
                                .accessibilityHidden(true)
                        }
                }
                Text(verbatim: value.lines)
                    .multilineTextAlignment(.leading)
                    .font(.body.monospaced())
                    .lineLimit(20)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .accessibilityIdentifier("verification.code")
            } header: {
                if snapshot.verified {
                    HStack {
                        Image(systemName: "checkmark.shield").foregroundColor(.secondary)
                        Text(verbatim: snapshot.name + " está verificado").textCase(nil)
                    }
                } else {
                    Text(verbatim: snapshot.name + " não está verificado").textCase(nil)
                }
            } footer: {
                Text("Para verificares a encriptação de ponta a ponta com o teu contacto, compara (ou lê) o código nos vossos dispositivos.")
            }
            Section {
                if snapshot.verified {
                    Button { update(.remove) } label: {
                        Label("Limpar verificação", systemImage: "shield")
                    }.accessibilityIdentifier("verification.clear")
                } else {
                    Button { scan = true } label: {
                        Label("Ler código", systemImage: "qrcode")
                    }.accessibilityIdentifier("verification.scan")
                    Button { update(.compared) } label: {
                        Label("Marcar como verificado", systemImage: "checkmark.shield")
                    }.accessibilityIdentifier("verification.mark")
                }
            }
            .disabled(work != nil || chat.busy)
            .foregroundColor(palette.ink)
        }
    }

    private var scanner: some View {
        NavigationView {
            XauInviteReader(suspended: live == nil, purpose: .verification) { digits in
                guard scan, live != nil else { return }
                scanned = digits
                scan = false
            }
            .navigationBarTitleDisplayMode(.large)
            .navigationTitle("Ler código")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { scanned = nil; scan = false }
                }
            }
        }
        .navigationViewStyle(.stack)
        .privacySensitive()
    }

    private func finishScan() {
        guard let digits = scanned else { return }
        scanned = nil
        update(.scanned(digits))
    }

    @MainActor private func load() async {
        guard live != nil else { return }
        loadFailed = false
        do {
            let value = try await chat.readVerification(in: bookmark)
            let image = await Task.detached(priority: .userInitiated) { XauInviteQR.render(value.code) }.value
            guard !Task.isCancelled, live != nil else { return }
            symbol = image
            code = value
        } catch {
            if !Task.isCancelled, live != nil { loadFailed = true }
        }
    }

    private func update(_ action: ContactVerification.Action) {
        guard let code, live != nil, work == nil else { return }
        work = Task { @MainActor in
            defer { work = nil }
            do {
                try await chat.updateVerification(code, action: action, in: bookmark)
                guard !Task.isCancelled, live != nil else { return }
                if action.verifying { dismiss() }
            } catch {
                guard !Task.isCancelled, live != nil else { return }
                let result = error as? ContactVerification.Issue ?? .unavailable
                if result == .closed { dismiss() }
                else { issue = result }
            }
        }
    }

    private func shareCode() {
        guard let code, live != nil, share == nil, work == nil else { return }
        let request = MessageShare { [weak chat, weak bookmark] in
            guard let bookmark, chat?.verificationView(in: bookmark) != nil,
                  UIApplication.shared.applicationState == .active,
                  UIApplication.shared.isProtectedDataAvailable else { return nil }
            return code.lines
        }
        if request.available { share = request }
    }

    private func cancelShare() {
        share?.cancel()
        share = nil
    }

    private func clear() {
        work?.cancel()
        work = nil
        scanned = nil
        scan = false
        cancelShare()
        code = nil
        symbol = nil
    }
}
