import SwiftUI
import UIKit

@MainActor
struct PairedThreadSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var phase
    @StateObject private var model = PairedConversation()
    @State private var replacing = false
    @State private var abandoning = false
    @State private var copied = false

    var body: some View {
        NavigationView {
            Group {
                if phase != .active {
                    Image(systemName: "lock.fill").accessibilityLabel("Conversa trancada")
                } else if let access = model.access {
                    content(access)
                } else {
                    VStack(spacing: 16) {
                        Image(systemName: "network.slash").font(.largeTitle)
                        Text("Ligação indisponível nesta versão").font(.headline)
                        Text("Falta a configuração validada da rede ou do acesso ao código desta versão. A conversa local continua disponível nas boas-vindas.")
                            .foregroundStyle(.secondary)
                    }
                    .multilineTextAlignment(.center)
                    .padding(24)
                    .accessibilityIdentifier("paired.disabled")
                }
            }
            .privacySensitive()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fechar") { model.closeSheet(); dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    if let access = model.access {
                        Menu {
                            Link("Termos da rede SimpleX", destination: access.terms)
                            Link("Código desta versão", destination: access.source)
                            if model.canAbandon {
                                Button("Abandonar convite", role: .destructive) { abandoning = true }
                            }
                            if model.stage == .ready && model.snapshot?.phase != .invalidated {
                                Button("Reiniciar ligação Tor") { model.startTor() }
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle").accessibilityLabel("Rede e código")
                        }
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
        .tint(XauXatPalette(scheme).ink)
        .onChange(of: phase) { phase in
            if phase != .active {
                replacing = false
                abandoning = false
                copied = false
                model.lock()
            }
        }
        .onDisappear { model.closeSheet() }
        .alert("Abandonar este convite?", isPresented: $abandoning) {
            Button("Cancelar", role: .cancel) {}
            Button("Abandonar", role: .destructive) {
                copied = false
                Task { await model.abandon() }
            }
        } message: {
            Text("Deixarás de receber pedidos deste convite. O link que já partilhaste poderá continuar no servidor. Para conversar será preciso outro convite.")
        }
        .alert("Criar uma conversa nova?", isPresented: $replacing) {
            Button("Cancelar", role: .cancel) {}
            Button("Criar outra") { Task { await model.reopen(replacingMissing: true) } }
        } message: {
            Text("A pasta anterior não foi encontrada. A nova conversa terá outra chave e precisa de outro convite.")
        }
    }

    private var title: String {
        if phase == .active, let current = model.snapshot, current.phase == .active { return current.name }
        return "Conversa por convite"
    }

    @ViewBuilder
    private func content(_ access: PairedAccess) -> some View {
        switch model.stage {
        case .permission:
            ScrollView {
                VStack(spacing: 20) {
                    Image(systemName: "lock.bubble.fill").font(.system(size: 44))
                    Text("XauXat 2.0").font(.title2.bold())
                    Text("O XauXat é uma aplicação independente para utilizar a rede SimpleX através do Tor.")
                    Text("Troca apenas mensagens de teste com uma pessoa. Mantém a conversa aberta para receber mensagens. O histórico fica cifrado neste iPhone.")
                    if let name = access.operatorName {
                        Text("Servidores geridos por \(name)").font(.subheadline.weight(.semibold))
                    } else {
                        VStack(spacing: 8) {
                            Text("Servidores desta versão").font(.subheadline.weight(.semibold))
                            ForEach(access.destinations, id: \.self) { address in
                                Text(verbatim: address).font(.system(.caption, design: .monospaced))
                            }
                        }
                    }
                    Link("Ler os termos da rede SimpleX", destination: access.terms)
                    Link("Consultar o código desta versão", destination: access.source)
                    Toggle("Tenho pelo menos 13 anos e autorização parental quando exigida no meu país.", isOn: $model.ageConfirmed)
                        .multilineTextAlignment(.leading)
                        .accessibilityIdentifier("paired.age")
                    XauXatPrimaryButton(label: "ACEITAR TERMOS E LIGAR", enabled: model.ageConfirmed, compactLabel: true) {
                        Task { await model.agree() }
                    }
                    .accessibilityIdentifier("paired.consent")
                }
                .multilineTextAlignment(.center)
                .padding(24)
            }
        case .opening:
            ProgressView("A verificar o histórico…")
        case .locked:
            retry("Conversa trancada")
        case .unavailable:
            retry("Não foi possível abrir o histórico deste iPhone.")
        case .missing:
            VStack {
                retry("A pasta da conversa não foi encontrada.")
                Button("Criar outra conversa") { replacing = true }
            }
        case .uncertain:
            retry("A operação foi interrompida. Verifica o histórico e o estado do convite antes de repetir.")
        case .ready:
            VStack(spacing: 0) {
                if model.snapshot?.phase != .invalidated { connection }
                if let notice = model.notice {
                    Text(verbatim: notice).font(.footnote).padding(10).background(.regularMaterial)
                }
                if let snapshot = model.snapshot, snapshot.phase == .active {
                    history(snapshot)
                    composer
                } else {
                    inviteForm
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(ConversationWallpaper(scheme: scheme))
        }
    }

    private func retry(_ reason: String) -> some View {
        VStack(spacing: 16) {
            Text(verbatim: reason).multilineTextAlignment(.center)
            Button("Reabrir conversa") { Task { await model.reopen() } }
        }
        .padding()
    }

    private var connection: some View {
        HStack(spacing: 8) {
            if !model.connected {
                ProgressView()
                Text("A ligar ao Tor…")
            } else if model.receivingIssue || model.sendingIssue {
                Label("A tentar restabelecer a ligação ao servidor…", systemImage: "arrow.clockwise")
            } else {
                Label("Tor ligado", systemImage: "lock.shield")
            }
        }
        .font(.footnote)
        .frame(maxWidth: .infinity)
        .padding(10)
        .background(.regularMaterial)
        .accessibilityIdentifier("paired.route")
    }

    private var inviteForm: some View {
        ScrollView {
            VStack(spacing: 18) {
                if let snapshot = model.snapshot {
                    switch snapshot.phase {
                    case .inviting:
                        Text("Convite de utilização única").font(.headline)
                        Text("Envia o link só à pessoa com quem queres conversar. O convite será removido da área de transferência ao fim de cinco minutos.")
                        Button {
                            UIPasteboard.general.setItems([["public.utf8-plain-text": snapshot.link]],
                                                          options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(300)])
                            copied = true
                        } label: {
                            Label(copied ? "Link copiado" : "Copiar link", systemImage: "doc.on.doc")
                        }
                        .accessibilityIdentifier("paired.copy")
                        Text("A aguardar a outra pessoa…").font(.footnote)
                    case .joining:
                        Text("A aguardar confirmação").font(.headline)
                        Text("Mantém esta conversa aberta enquanto a outra pessoa confirma o pedido.")
                    case .consent:
                        Text(verbatim: snapshot.name).font(.headline)
                        Text("Recebeste um pedido. Confirma com a pessoa que foi ela a usar o convite antes de aceitares.")
                        nameField
                        XauXatPrimaryButton(label: "ACEITAR PEDIDO", enabled: model.validName && model.connected,
                                             compactLabel: true) { Task { await model.confirm() } }
                            .accessibilityIdentifier("paired.accept")
                    case .invalidated:
                        Text("Este convite já não é válido.").font(.headline)
                        Text("O pedido recebido não era compatível com esta versão.")
                        Button("Usar outro convite") { abandoning = true }
                    case .active:
                        EmptyView()
                    }
                } else {
                    Text("Iniciar conversa").font(.headline)
                    XauXatPrimaryButton(label: "CRIAR CONVITE", enabled: model.connected, compactLabel: true) {
                        Task { await model.invite() }
                    }
                    .accessibilityIdentifier("paired.invite")
                    Divider()
                    Text("Recebeste um convite?").font(.headline)
                    nameField
                    TextField("Cola aqui o link", text: edit(\.invitation))
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("paired.link")
                    XauXatPrimaryButton(label: "PEDIR PARA ENTRAR",
                                         enabled: model.connected && model.validName && !model.invitation.isEmpty,
                                         compactLabel: true) { Task { await model.join() } }
                        .accessibilityIdentifier("paired.join")
                }
                if model.busy { ProgressView() }
            }
            .multilineTextAlignment(.center)
            .disabled(model.busy)
            .padding(20)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
            .padding(16)
        }
    }

    // Ignore delayed editable-control callbacks after lock or submission.
    private func edit(_ field: ReferenceWritableKeyPath<PairedConversation, String>) -> Binding<String> {
        Binding(get: { model[keyPath: field] }, set: { value in
            guard phase == .active, model.stage == .ready, !model.busy else { return }
            model[keyPath: field] = value
        })
    }

    private var nameField: some View {
        TextField("O teu nome nesta conversa", text: edit(\.name))
            .textFieldStyle(.roundedBorder)
            .disableAutocorrection(true)
            .accessibilityIdentifier("paired.name")
    }

    private func history(_ snapshot: PairedSnapshot) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 8) {
                    if snapshot.rows.isEmpty {
                        Text("Já podem trocar mensagens de teste.")
                            .font(.footnote)
                            .padding(10)
                            .background(.regularMaterial, in: Capsule())
                    }
                    ForEach(snapshot.rows, id: \.rowID) { row in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(verbatim: row.text).fixedSize(horizontal: false, vertical: true)
                            Text(verbatim: row.status).font(.caption2).foregroundStyle(.secondary)
                        }
                        .modifier(ChatBubbleStyle(outgoing: row.rowID.outgoing))
                        .accessibilityIdentifier("paired.bubble")
                    }
                }
                .padding(12)
            }
            .onAppear {
                if let last = snapshot.rows.last { proxy.scrollTo(last.rowID, anchor: .bottom) }
            }
            .onChange(of: snapshot.rows.last?.rowID) { last in
                if let last = last { proxy.scrollTo(last, anchor: .bottom) }
            }
        }
    }

    private var composer: some View {
        let outline = RoundedRectangle(cornerRadius: 21)
        return HStack(spacing: 4) {
            TextField("Mensagem", text: edit(\.draft))
                .submitLabel(.send)
                .disableAutocorrection(true)
                .onSubmit { Task { await model.enqueue() } }
                .accessibilityIdentifier("paired.composer")
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(scheme == .dark ? XauXatPalette(scheme).background : Color.white, in: outline)
                .overlay(outline.strokeBorder(Color.secondary.opacity(0.35), lineWidth: 0.5).allowsHitTesting(false))
                .disabled(model.busy)
            if model.busy {
                ProgressView().frame(width: 44, height: 44)
            } else {
                Button {
                    Task { await model.enqueue() }
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 35))
                        .frame(width: 44, height: 44)
                }
                .disabled(!model.canSend)
                .accessibilityLabel("Enviar mensagem")
                .accessibilityIdentifier("paired.send")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(.regularMaterial)
    }
}
