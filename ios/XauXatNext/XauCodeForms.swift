// XauXat 370, ComposeView, MsgContentView and AppSheet. See ios/NOTICE.md.
import SwiftUI

/// Keep the credential and any opened payload within one presentation.
/// The caller checks the profile, route and current item, including while
/// an asynchronous transfer is in progress.
@MainActor
private struct XauCodeBoundary: ViewModifier {
    let active: Bool
    let close: () -> Void
    let clear: () -> Void

    func body(content: Content) -> some View {
        ZStack {
            if active { content.privacySensitive() }
        }
        .onAppear { if !active { close() } }
        .onChange(of: active) { if !$0 { close() } }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in close() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in close() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.userDidTakeScreenshotNotification)) { _ in close() }
        .onReceive(NotificationCenter.default.publisher(for: UIScreen.capturedDidChangeNotification)) { _ in
            if UIScreen.main.isCaptured { close() }
        }
        .onDisappear(perform: clear)
    }

    static func canPresent(_ scene: ScenePhase, permit: ProfilePermit) -> Bool {
        scene == .active && UIApplication.shared.applicationState == .active &&
        UIApplication.shared.isProtectedDataAvailable && !UIScreen.main.isCaptured && (try? permit.check()) != nil
    }
}

@MainActor
struct XauCodeSetup: View {
    // XauXat 0.0.1 8d263036 · Chat/ComposeMessage/ComposeView.swift · AGPLv3.
    let payload: XauCodePayload?
    let current: @MainActor () -> Bool
    let send: @MainActor (XauCodeEnvelope, ProfilePermit) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @State private var form = XauCodeForm()
    @State private var permit = ProfilePermit()
    @State private var work: Task<Void, Never>?
    @State private var problem: String?
    @State private var uncertain = false

    init(payload: XauCodePayload? = nil, current: @escaping @MainActor () -> Bool,
         send: @escaping @MainActor (XauCodeEnvelope, ProfilePermit) async throws -> Void) {
        self.payload = payload
        self.current = current
        self.send = send
    }

    private var active: Bool { XauCodeBoundary.canPresent(scene, permit: permit) && current() }

    var body: some View {
        NavigationView {
            XauXatSettingsList(isForm: true) {
                if payload == nil && !uncertain {
                    Section {
                        TextEditor(text: $form.text)
                            .disableAutocorrection(true)
                            .frame(minHeight: 78)
                            .accessibilityLabel("Mensagem protegida")
                            .accessibilityIdentifier("code.text")
                    } header: { Text("Mensagem protegida") }
                }
                if !uncertain { settings }
                if let problem { Text(verbatim: problem).foregroundColor(.red) }
            }
            .disabled(work != nil)
            .navigationTitle("Código do conteúdo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(uncertain ? "Fechar" : "Cancelar", action: close)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if work != nil { ProgressView() }
                    else if !uncertain {
                        Button("Proteger e enviar", action: submit)
                            .disabled(form.code.isEmpty || form.confirmation.isEmpty || !active)
                            .accessibilityIdentifier("code.send")
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
        .interactiveDismissDisabled(work != nil || !form.text.isEmpty || !form.code.isEmpty || !form.confirmation.isEmpty)
        .modifier(XauCodeBoundary(active: active, close: close, clear: clear))
    }

    @ViewBuilder private var settings: some View {
        Section {
            SecureField("Código", text: $form.code)
                .textContentType(.newPassword)
                .privacySensitive()
                .accessibilityIdentifier("code.value")
            SecureField("Confirmar código", text: $form.confirmation)
                .textContentType(.newPassword)
                .privacySensitive()
                .accessibilityIdentifier("code.confirm")
        } header: {
            Text("Proteger conteúdo")
        } footer: {
            Text("Partilha o código por outro canal seguro. O XauXat não envia nem guarda o código.")
        }

        Section {
            Picker("Máximo de tentativas", selection: $form.limit) {
                Text("3 tentativas").tag(Optional(3))
                Text("5 tentativas").tag(Optional(5))
                Text("10 tentativas").tag(Optional(10))
                Text("Sem limite").tag(nil as Int?)
            }
            // XauCodeForm.limit resets destroy when the user selects unlimited.
            Toggle("Destruir após a última tentativa falhada", isOn: $form.destroy)
                .disabled(form.limit == nil)
        } footer: {
            if form.destroy {
                Text("Após o último erro, o conteúdo fica inacessível neste dispositivo. Outras cópias podem continuar a existir.")
            } else {
                Text("As tentativas ficam registadas no dispositivo de quem abre a mensagem, mesmo após reiniciar a app.")
            }
        }
    }

    private func submit() {
        guard active, work == nil, !uncertain else { return }
        problem = form.problem(media: payload != nil)
        guard problem == nil else { return }
        let item = payload ?? XauCodePayload(text: form.text)
        let code = form.code, limit = form.limit, destroy = form.destroy, authorization = permit
        work = Task { @MainActor in
            defer { work = nil }
            do {
                guard active, !Task.isCancelled else { return }
                let envelope = try await Task.detached(priority: .userInitiated) {
                    try authorization.check()
                    return try XauCodeEnvelope.seal(item, code: code, maxAttempts: limit, destroyAfterMaxAttempts: destroy)
                }.value
                guard active, !Task.isCancelled else { return }
                try await send(envelope, authorization)
                guard active, !Task.isCancelled else { return }
                close()
            } catch {
                guard active, !Task.isCancelled else { return }
                if (error as? PairedFailure) == .uncertain {
                    form = XauCodeForm()
                    uncertain = true
                    problem = "Não foi possível confirmar o envio. Verifica a conversa antes de tentar novamente."
                } else if (error as? XauCodeError) == .tooLarge {
                    problem = "O conteúdo protegido excede o tamanho permitido."
                } else {
                    problem = "Não foi possível enviar o conteúdo protegido."
                }
            }
        }
    }

    private func clear() {
        permit.revoke()
        work?.cancel()
        form = XauCodeForm()
    }

    private func close() {
        clear()
        dismiss()
    }
}

@MainActor
struct XauCodeUnlock<Content: View>: View {
    // XauXat 0.0.1 8d263036 · Chat/ChatItem/MsgContentView.swift · AGPLv3.
    let envelope: XauCodeEnvelope
    let owner: UUID
    let current: @MainActor () -> Bool
    let prepare: @MainActor (XauCodePayload, ProfilePermit) async throws -> Void
    @ViewBuilder let content: (XauCodePayload) -> Content
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @State private var permit = ProfilePermit()
    @State private var work: Task<Void, Never>?
    @State private var code = ""
    @State private var status: XauCodeStatus?
    @State private var opened: XauCodePayload?
    @State private var unavailable = false

    init(envelope: XauCodeEnvelope, owner: UUID, current: @escaping @MainActor () -> Bool,
         prepare: @escaping @MainActor (XauCodePayload, ProfilePermit) async throws -> Void = { _, _ in },
         @ViewBuilder content: @escaping (XauCodePayload) -> Content) {
        self.envelope = envelope
        self.owner = owner
        self.current = current
        self.prepare = prepare
        self.content = content
    }

    private var active: Bool { XauCodeBoundary.canPresent(scene, permit: permit) && current() }
    private var canUnlock: Bool {
        active && work == nil && opened == nil && !unavailable && status?.canUnlock == true &&
        (try? XauCodeEnvelope.normalized(code)) != nil
    }

    var body: some View {
        NavigationView {
            Group {
                if let opened, active { content(opened).privacySensitive() }
                else { entry }
            }
            .navigationTitle(opened == nil ? "Desbloquear conteúdo" : "Conteúdo protegido")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(opened == nil ? "Cancelar" : "Fechar", action: close)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if work != nil { ProgressView() }
                    else if opened == nil && !unavailable && status?.canUnlock == true {
                        Button("Desbloquear", action: unlock).disabled(!canUnlock)
                            .accessibilityIdentifier("code.unlock")
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
        .interactiveDismissDisabled(work != nil)
        .modifier(XauCodeBoundary(active: active, close: close, clear: clear))
        .task {
            guard active else { return }
            let result = try? await XauCodeAccess.shared.status(envelope, owner: owner)
            guard active, !Task.isCancelled else { return }
            status = result
            unavailable = result == nil
        }
    }

    private var entry: some View {
        XauXatSettingsList(isForm: true) {
            if unavailable {
                Text("Não foi possível abrir o conteúdo protegido.").foregroundColor(.red)
            } else if let status {
                Section {
                    SecureField("Código", text: $code)
                        .textContentType(.password)
                        .privacySensitive()
                        .disabled(work != nil || !status.canUnlock)
                        .onSubmit(unlock)
                        .accessibilityIdentifier("code.entry")
                } footer: {
                    if let remaining = status.remaining {
                        Text("O código é verificado neste dispositivo e nunca é enviado. Tentativas restantes: \(remaining).")
                    } else {
                        Text("O código é verificado neste dispositivo e nunca é enviado.")
                    }
                }

                switch status {
                case .ready: EmptyView()
                case let .rejected(remaining):
                    if let remaining {
                        Text("Código incorreto. Tentativas restantes: \(remaining).")
                            .foregroundColor(.red)
                    } else {
                        Text("Código incorreto.").foregroundColor(.red)
                    }
                case .exhausted:
                    Text("Sem tentativas disponíveis. Já não podes desbloquear este conteúdo neste dispositivo.")
                        .foregroundColor(.red)
                case .destroyed:
                    Text("Conteúdo destruído neste dispositivo.").foregroundColor(.red)
                }
            } else { ProgressView() }
        }
    }

    private func unlock() {
        guard canUnlock else { return }
        let value = code
        code = ""
        work = Task { @MainActor in
            defer { work = nil }
            do {
                guard active, !Task.isCancelled else { return }
                let item = try await XauCodeAccess.shared.unlock(envelope, code: value, owner: owner, permit: permit)
                guard active, !Task.isCancelled else { return }
                // Single-view media must be consumed successfully before
                // producing its first frame, even when the code was valid.
                try await prepare(item, permit)
                guard active, !Task.isCancelled else { return }
                opened = item
            } catch {
                guard active, !Task.isCancelled else { return }
                if case let XauCodeError.denied(result) = error { status = result }
                else { unavailable = true }
            }
        }
    }

    private func clear() {
        permit.revoke()
        work?.cancel()
        code = ""
        opened = nil
    }

    private func close() {
        clear()
        dismiss()
    }
}
