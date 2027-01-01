// CallSettings.swift, XauXat 0.0.1 8d263036. Evgeny, copyright © 2022 SimpleX Chat.
// RTCServers from XauXat 370.
// See ios/NOTICE.md and LICENSE.reference.
import SwiftUI

@MainActor
struct XauCallSettings: View {
    let owner: UUID

    @Environment(\.colorScheme) private var colorScheme
    private var palette: XauXatPalette { XauXatPalette(colorScheme) }

    var body: some View {
        VStack {
            XauXatSettingsList {
                Section {
                    NavigationLink {
                        XauCallServers(owner: owner).id(owner)
                    } label: {
                        Text("Servidores TURN do WebRTC")
                    }
                    .accessibilityIdentifier("calls.servers")
                    Toggle("Usar sempre um relay", isOn: .constant(true))
                        .disabled(true)
                } header: {
                    Text("Definições")
                        .foregroundColor(palette.muted)
                } footer: {
                    Text("O áudio passa pelo relay fora do Tor. O relay pode ver o teu endereço IP e a duração da chamada. O contacto recebe apenas os endereços dos relays.")
                        .foregroundColor(palette.muted)
                }

                Section {
                    Toggle("Mostrar chamadas no histórico do telefone", isOn: .constant(false))
                        .disabled(true)
                } header: {
                    Text("Interface")
                        .foregroundColor(palette.muted)
                } footer: {
                    Text("O XauXat mantém as chamadas fora do histórico do iPhone.")
                }

                Section(header: Text("Limitações").foregroundColor(palette.muted)) {
                    VStack(alignment: .leading, spacing: 8) {
                        textListItem("1.", "Não uses o XauXat para chamadas de emergência.")
                        textListItem("2.", "Mantém o XauXat aberto durante a chamada.")
                    }
                    .font(.callout)
                    .padding(.vertical, 8)
                }
            }
        }
        .navigationBarHidden(false)
        .navigationTitle("Chamadas")
    }
}

private func textListItem(_ n: String, _ text: LocalizedStringKey) -> some View {
    ZStack(alignment: .topLeading) {
        Text(n)
        Text(text).frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 20)
    }
}

@MainActor
private struct XauCallServers: View {
    // UserSettings/RTCServers.swift · XauXat 0.0.1 8d263036 · Evgeny, © 2022 SimpleX Chat.
    private let serversFont = Font.custom("Menlo", size: 14)
    let owner: UUID
    @Environment(\.scenePhase) private var scene
    @State private var summary: XauCallOptions.Summary?
    @State private var editing = false
    @State private var entries: [Entry] = []
    @State private var action: Action?
    @State private var issue: Issue?
    @State private var confirmReset = false

    private struct Entry: Identifiable {
        let id = UUID()
        var uri = ""
    }
    private enum Action: Equatable { case load, replace, reset }
    private enum Issue { case invalid, storage }

    private var custom: Bool {
        switch summary {
        case .custom, .unreadable: return true
        default: return false
        }
    }

    var body: some View {
        XauXatSettingsList {
            if let summary {
                Section {
                    Toggle("Configurar servidores TURN", isOn: Binding(
                        get: { editing || custom },
                        set: { enabled in
                            if enabled { beginEdit() }
                            else if custom { confirmReset = true }
                            else { cancelEdit() }
                        }
                    ))
                    .accessibilityIdentifier("calls.servers.override")
                } footer: {
                    switch summary {
                    case .preset(0): Text("Esta versão não inclui servidores predefinidos. Adiciona um servidor para fazer ou receber chamadas.")
                    case .preset: Text("Estás a usar os servidores predefinidos.")
                    case .custom: Text("Estes servidores aplicam-se apenas às próximas chamadas deste perfil.")
                    case .unreadable: Text("A configuração guardada é inválida. Substitui os servidores ou repõe a predefinição.")
                    }
                }
                if editing { editor }
                else if custom {
                    Section {
                        if case let .custom(endpoints) = summary {
                            ScrollView {
                                Text(verbatim: endpoints.joined(separator: "\n"))
                                    .font(serversFont)
                                    .frame(minHeight: 0, alignment: .topLeading)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .privacySensitive()
                            }
                            .frame(height: 160)
                        }
                    } header: {
                        Text("Servidores TURN (um por linha)")
                    } footer: {
                        HStack(spacing: 20) {
                            Button("Editar", action: beginEdit)
                            Button("Repor predefinição", role: .destructive) { confirmReset = true }
                        }
                        .buttonStyle(.borderless)
                        .font(.body)
                    }
                }
            }
            if let issue {
                Section {
                    if issue == .invalid {
                        Text("Confirma o endereço, a porta, o utilizador e a palavra-passe de cada servidor. Usa até oito servidores sem repetições.")
                    } else {
                        Text("Não foi possível aceder ao Porta‑chaves do iPhone.")
                        if summary == nil { Button("Tentar novamente") { action = .load } }
                    }
                }
            }
            if action != nil { ProgressView() }
        }
        .disabled(action != nil || scene != .active)
        .navigationTitle("Servidores TURN")
        .privacySensitive()
        .alert("Repor os servidores predefinidos?", isPresented: $confirmReset) {
            Button("Cancelar", role: .cancel) {}
            Button("Repor", role: .destructive) { action = .reset }
        } message: {
            if XauCallRelay.bundled.isEmpty {
                Text("Os servidores deste perfil serão apagados. As chamadas ficam indisponíveis até adicionares outro servidor.")
            } else {
                Text("Os servidores e as credenciais deste perfil serão apagados do iPhone.")
            }
        }
        .onAppear { if scene == .active { action = .load } }
        .task(id: action) { await perform() }
        .onChange(of: scene) { phase in
            if phase == .active { action = .load }
            else { clear() }
        }
        .onDisappear(perform: clear)
    }

    private var editor: some View {
        Section {
            ForEach($entries) { $entry in
                HStack {
                    SecureField("Endereço com credenciais", text: $entry.uri)
                        .font(serversFont)
                        .keyboardType(.asciiCapable)
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                        .privacySensitive()
                    if entries.count > 1 {
                        Button(role: .destructive) {
                            let id = entry.id
                            entries.removeAll { $0.id == id }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Remover servidor")
                    }
                }
            }
            if entries.count < 8 {
                Button("Adicionar servidor") { entries.append(Entry()) }
            }
        } header: {
            Text("Servidores TURN (um por linha)")
        } footer: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 20) {
                    Button("Cancelar", role: .cancel, action: cancelEdit)
                    Button("Guardar") { action = .replace }
                        .disabled(entries.contains { $0.uri.isEmpty })
                        .accessibilityIdentifier("calls.servers.save")
                }
                .buttonStyle(.borderless)
                .font(.body)
                Text("Um endereço por campo, com a porta indicada. Podes colar a lista da versão anterior.")
                Text(verbatim: "turns:utilizador:senha@relay.exemplo.pt:443?transport=tcp")
                    .font(.system(.caption, design: .monospaced))
                Text("Usa turn ou turns. Escreve %40 para um @ nas credenciais. O iPhone guarda a lista no Porta‑chaves.")
                if custom { Text("Guardar substitui toda a lista atual.") }
            }
        }
    }

    private func beginEdit() {
        issue = nil
        entries = [Entry()]
        editing = true
    }

    private func cancelEdit() {
        issue = nil
        entries.removeAll()
        editing = false
    }

    private func clear() {
        action = nil
        summary = nil
        confirmReset = false
        cancelEdit()
    }

    private func perform() async {
        guard let action, scene == .active else { return }
        let options = XauCallOptions.shared
        do {
            let result: XauCallOptions.Summary
            switch action {
            case .load: result = try await options.summary(for: owner)
            case .replace: result = try await options.replace(entries.map(\.uri), for: owner)
            case .reset: result = try await options.reset(for: owner)
            }
            guard !Task.isCancelled, self.action == action, scene == .active else { return }
            summary = result
            cancelEdit()
        } catch {
            guard !Task.isCancelled, self.action == action, scene == .active else { return }
            if case XauCallError.configuration = error { issue = .invalid }
            else { issue = .storage }
        }
        self.action = nil
    }
}
