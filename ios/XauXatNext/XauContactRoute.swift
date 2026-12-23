import SwiftUI

// XauXat 370, ChatInfoView encryption and server sections. See ios/NOTICE.md.
@MainActor
struct XauContactRoute: View {
    @ObservedObject var chat: PairedConversation
    let bookmark: ConversationBookmark
    let unavailable: () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var route: ContactRoute?
    @State private var reload = 0
    @State private var loading = true
    private var palette: XauXatPalette { XauXatPalette(scheme) }

    private struct Refresh: Equatable {
        let session: ObjectIdentifier
        let connected: Bool
        let request: Int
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
                .disabled(loading)
                .task(id: refresh) { await update(refresh) }
                Button(action: unavailable) {
                    Label("Alterar endereço de receção", systemImage: "arrow.triangle.2.circlepath")
                        .foregroundColor(palette.ink)
                }
                if let route {
                    servers("Receção via", symbol: "arrow.down.circle", route.receiving)
                    servers("Envio via", symbol: "arrow.up.circle", route.sending)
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

    private func update(_ request: Refresh) async {
        loading = true
        route = nil
        let value = try? await chat.readConnection(in: bookmark)
        guard !Task.isCancelled, request == refresh, chat.verificationView(in: bookmark) != nil else { return }
        route = value
        loading = false
    }
}
