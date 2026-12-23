import SwiftUI

// XauXat 370, ChatInfoView encryption and server sections. See ios/NOTICE.md.
@MainActor
struct XauContactRoute: View {
    @ObservedObject var chat: PairedConversation
    let bookmark: ConversationBookmark
    @Environment(\.colorScheme) private var scheme
    @State private var route: ContactRoute?
    @State private var reload = 0
    @State private var loading = true
    @State private var approval: Approval?
    @State private var changing = false
    @State private var issue: String?
    private var palette: XauXatPalette { XauXatPalette(scheme) }

    private struct Refresh: Equatable {
        let session: ObjectIdentifier
        let connected: Bool
        let request: Int
    }

    private struct Approval {
        let route: ContactRoute
        let action: ContactRoute.Action
    }

    private var refresh: Refresh {
        Refresh(session: ObjectIdentifier(bookmark), connected: chat.connected, request: reload)
    }

    var body: some View {
        if chat.verificationView(in: bookmark) != nil {
            Section {
                HStack {
                    Label("Cifragem ponta a ponta", systemImage: "lock.shield")
                    Spacer()
                    if let route {
                        Text(route.pqEnabled ? "Pós-quântica" : "Padrão")
                            .foregroundColor(.secondary).multilineTextAlignment(.trailing)
                    } else { Text("—").foregroundColor(.secondary) }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("people.encryption")
            }
            Section {
                Button { reload += 1 } label: {
                    HStack {
                        if loading {
                            ProgressView()
                            Text("A consultar a ligação…")
                        } else if let route {
                            Label(route.network, systemImage: route.subscribed ? "checkmark.circle" : "clock")
                        } else {
                            Label("Tentar novamente", systemImage: "exclamationmark.circle")
                        }
                        Spacer()
                        Image(systemName: "arrow.clockwise").accessibilityHidden(true)
                    }
                    .foregroundColor(palette.ink)
                }
                .accessibilityIdentifier("people.subscription")
                .accessibilityHint("Atualiza a informação local da ligação.")
                .disabled(loading || changing)
                .task(id: refresh) { await follow(refresh) }
                if let route {
                    switchControls(route)
                    servers("Receção via", symbol: "arrow.down.circle", route.receiving)
                    servers("Envio via", symbol: "arrow.up.circle", route.sending)
                }
                if let issue {
                    Text(verbatim: issue).font(.footnote).foregroundColor(palette.danger)
                }
            } header: {
                Text("Servidores")
            } footer: {
                if let route {
                    VStack(alignment: .leading, spacing: 4) {
                        if route.confirmationPending { Text("A aguardar confirmação da ligação.") }
                        Text("Versão do agente \(Int(route.agentVersion)) · \(route.torReady ? "Tor disponível" : "Tor indisponível")")
                        Text("A subscrição indica se este dispositivo recebe da fila. O estado do contacto é privado.")
                    }
                } else if !loading {
                    Text("Não foi possível consultar a ligação.")
                }
            }
        }
    }

    private func servers(_ title: LocalizedStringKey, symbol: String, _ values: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: symbol)
            ForEach(values.indices, id: \.self) { i in
                Text(verbatim: values[i])
                    .font(.system(.footnote, design: .monospaced))
                    .foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
    }

    @ViewBuilder private func switchControls(_ info: ContactRoute) -> some View {
        let action: ContactRoute.Action = info.switchState == .idle ? .start : .abort
        if changing {
            HStack { ProgressView(); Text("A atualizar o endereço…") }
        } else {
            if let status = info.status { Text(verbatim: status).foregroundColor(.secondary) }
            if action == .start || info.canAbort {
                Button { approval = Approval(route: info, action: action) } label: {
                    Label(action.title, systemImage: action == .start ? "arrow.triangle.2.circlepath" : "xmark.circle")
                        .foregroundColor(action == .start ? palette.ink : palette.danger)
                }
                .disabled(chat.busy || (action == .start && (!info.canSwitch || !chat.connected)))
                .accessibilityIdentifier(action == .start ? "people.switch" : "people.switch.abort")
                .confirmationDialog(approval?.action.title ?? "Endereço de receção", isPresented: Binding(
                    get: { approval != nil }, set: { if !$0 { approval = nil } }
                ), titleVisibility: .visible, presenting: approval) { choice in
                    Button(choice.action.title) { confirm(choice) }
                    Button("Voltar", role: .cancel) {}
                } message: { choice in Text(verbatim: choice.action.explanation) }
            }
        }
    }

    private func confirm(_ choice: Approval) {
        guard !changing, route == choice.route, chat.verificationView(in: bookmark) != nil else { return }
        changing = true
        issue = nil
        Task { @MainActor in
            defer { changing = false; reload += 1 }
            do {
                try await chat.changeAddress(choice.action, approved: choice.route, in: bookmark)
            } catch {
                guard chat.verificationView(in: bookmark) != nil else { return }
                switch error as? PairedFailure {
                case .network, .blocked: issue = "Verifica a ligação ao Tor e o estado do endereço antes de repetir."
                case .refused, .invalid: issue = "A ligação mudou. Confirma o estado atual do endereço."
                default: issue = "Não foi possível confirmar a operação. Consulta o estado do endereço."
                }
            }
        }
    }

    private func follow(_ request: Refresh) async {
        loading = true
        approval = nil
        route = nil
        repeat {
            let value = try? await chat.readConnection(in: bookmark)
            guard !Task.isCancelled, request == refresh, chat.verificationView(in: bookmark) != nil else { return }
            loading = false
            if !changing, approval == nil {
                route = value
                guard let value, request.connected, value.switchState != .idle || value.sending.count > 1 else { return }
            }
            do { try await Task.sleep(nanoseconds: 3_000_000_000) } catch { return }
        } while !Task.isCancelled && request == refresh && chat.verificationView(in: bookmark) != nil
    }
}
