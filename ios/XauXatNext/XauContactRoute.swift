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
        let action: ContactRoute.Action = info.switchState != .idle ? .abort : info.offerRecovery ? .recover : .start
        if changing {
            HStack { ProgressView(); Text("A atualizar a ligação…") }
        } else {
            if let status = info.status { Text(verbatim: status).foregroundColor(.secondary) }
            if info.recoveryState == .newInvitation && info.switchState == .idle {
                XauReinviteContact(previous: chat, bookmark: bookmark)
            } else if action != .abort && info.recoveryState != .retrying || info.canAbort {
                Button { approval = Approval(route: info, action: action) } label: {
                    Label(action.title, systemImage: action == .abort ? "xmark.circle" : "arrow.triangle.2.circlepath")
                        .foregroundColor(action == .abort ? palette.danger : palette.ink)
                }
                .disabled(chat.busy || (action != .abort && !chat.connected) || (action == .start && !info.canSwitch))
                .accessibilityIdentifier(action == .recover ? "people.recover" :
                    action == .start ? "people.switch" : "people.switch.abort")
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
                try await chat.updateConnection(choice.action, approved: choice.route, in: bookmark)
            } catch {
                guard chat.verificationView(in: bookmark) != nil else { return }
                switch error as? PairedFailure {
                case .network, .blocked: issue = "Verifica a ligação ao Tor antes de repetir."
                case .refused, .invalid: issue = "A ligação mudou. Confirma o estado atual."
                default: issue = "Não foi possível confirmar a operação. Consulta o estado da ligação."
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
                guard let value, request.connected, value.needsRefresh else { return }
            }
            do { try await Task.sleep(nanoseconds: 3_000_000_000) } catch { return }
        } while !Task.isCancelled && request == refresh && chat.verificationView(in: bookmark) != nil
    }
}

@MainActor
private struct XauReinviteContact: View {
    @ObservedObject var previous: PairedConversation
    let bookmark: ConversationBookmark
    @EnvironmentObject private var directory: XauConversations
    @EnvironmentObject private var profile: XauProfile
    @Environment(\.scenePhase) private var scene
    @State private var destination: Destination?
    @State private var full = false

    private struct Destination: Identifiable {
        let id = UUID()
        let owner: UUID
        let chat: PairedConversation
    }

    var body: some View {
        Button {
            guard scene == .active, !directory.restoring, let owner = profile.slotID,
                  previous.verificationView(in: bookmark) != nil else { return }
            guard let next = directory.available(), next !== previous else { full = true; return }
            destination = Destination(owner: owner, chat: next)
        } label: { Label("Criar novo convite", systemImage: "qrcode") }
        .disabled(previous.busy || directory.restoring)
        .accessibilityIdentifier("people.reinvite")
        .sheet(item: $destination) { target in
            if let name = profile.name, target.owner == profile.slotID, previous.verificationView(in: bookmark) != nil {
                XauNewChat(name: name, chat: target.chat, directory: directory, scan: false, creating: true) {
                    destination = nil
                }
                .task(id: scene) {
                    guard scene == .active, profile.slotID == target.owner else { return }
                    await directory.prepare(target.chat, profile: profile)
                }
            }
        }
        .alert("Limite de conversas", isPresented: $full) {
            Button("OK", role: .cancel) {}
        } message: { Text("Cancela um convite pendente para libertar espaço.") }
    }
}
