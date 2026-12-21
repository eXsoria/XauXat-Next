// Adaptado de eXsoria/XauXat 141caa446, XauXatHomeView, SettingsView e XauXatSupportView.
// 2026-12-21 · Estado de demonstração sem rede, compras ou acesso à base. Ver ios/LICENSE.reference.
import SwiftUI
import UIKit

struct AccountPlus: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = XauXatPalette(scheme)
        XauXatSettingsPage(spacing: 0) {
            VStack(spacing: 12) {
                Image("xauxat-mask")
                    .renderingMode(.template).resizable().scaledToFit()
                    .foregroundStyle(palette.ivory).frame(width: 62)
                Text("XauXat Plus")
                    .font(.system(size: 28, weight: .bold)).foregroundStyle(palette.ink)
                Text("Mais privacidade. Mais controlo.")
                    .font(.system(size: 13)).foregroundStyle(palette.muted)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 30)
            XauXatSettingsCard(palette: palette) {
                XauXatValueRow(palette: palette, title: "Plano mensal", value: "—")
                XauXatValueRow(palette: palette, title: "Estado", value: "Incluído", showSeparator: false)
            }
            Label("Cofres partilhados", systemImage: "person.2.fill")
                .foregroundStyle(palette.ink)
                .padding(.leading, 6)
                .padding(.top, 12)
            Text("Na beta de referência o XauXat Plus está incluído automaticamente. Esta demonstração não efetua compras nem valida subscrições.")
                .font(.system(size: 13))
                .foregroundStyle(palette.muted)
                .padding(.horizontal, 6)
                .padding(.top, 12)
        }
        .navigationBarHidden(false)
        .navigationTitle("XauXat Plus")
    }
}

struct AccountConnection: View {
    @ObservedObject private var account = AccountSession.shared
    @Environment(\.colorScheme) private var scheme
    @State private var checked = false
    @State private var copied = false

    private var report: String {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        let probe = checked ? "blocked" : "not_run"
        return "XauXat Next (\(build))\nmode=demo\ntor=unavailable\nprobe=\(probe)\nstore_open=false"
    }

    var body: some View {
        let palette = XauXatPalette(scheme)
        XauXatSettingsPage(spacing: 22) {
            Text("O XauXat usa o Tor integrado para contactar os servidores de mensagens. A demonstração está desligada da rede.")
                .font(.system(size: 15)).foregroundStyle(palette.muted)
            XauXatSettingsCard(palette: palette) {
                XauXatValueRow(palette: palette, title: "Tor integrado", value: "Indisponível")
                XauXatValueRow(palette: palette, title: "Rota de mensagens", value: "Onion obrigatório")
                XauXatValueRow(palette: palette, title: "Relay intermédio", value: "Sempre")
                XauXatValueRow(palette: palette, title: "Última verificação", value: checked ? "Bloqueada" : "Por verificar", showSeparator: false)
            }
            XauXatSettingsCard(palette: palette) {
                Picker("Simular aviso na lista", selection: $account.notice) {
                    Text("Sem aviso").tag(XauXatRelayNotice.Level?.none)
                    Text("A ligar").tag(XauXatRelayNotice.Level?.some(.connecting))
                    Text("Instável").tag(XauXatRelayNotice.Level?.some(.unstable))
                }.padding()
            }
            XauXatPrimaryButton(label: "Verificar ligação", enabled: true) {
                checked = true
                copied = false
            }
            .accessibilityIdentifier("account.connection.check")
            if checked {
                Text("Sem motor ativo. A verificação parou antes de contactar qualquer servidor.")
                    .font(.footnote).foregroundStyle(palette.danger)
                    .accessibilityIdentifier("account.connection.blocked")
            }
            XauXatSettingsSection {
                XauXatValueRow(palette: palette, title: "SimpleX e Flux", value: "SMP e XFTP", showSeparator: false)
            } header: {
                Text("Operadores de referência")
            } footer: {
                Text("Os operadores da build 368 suportam armazenamento e encaminhamento. Esta sessão não aceita condições em teu nome.")
            }
            Button(copied ? "Diagnóstico copiado" : "Copiar diagnóstico da ligação") {
                UIPasteboard.general.setItems([["public.utf8-plain-text": report]],
                                             options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
                copied = true
            }
            .font(.system(size: 14, weight: .bold))
            .foregroundStyle(palette.ink)
            Text("Inclui apenas a compilação, o modo de demonstração e o estado local da verificação. Não contém nomes, mensagens, contactos, endereços de servidores ou chaves.")
                .font(.caption).foregroundStyle(palette.muted)
        }
        .navigationBarHidden(false)
        .navigationTitle("Ligação privada")
    }
}

struct AccountSupport: View {
    @State private var showingConversation = false

    var body: some View {
        XauXatSettingsPage {
            XauXatSettingsSection {
                Button { showingConversation = true } label: {
                    Label("Contactar o apoio do XauXat", systemImage: "bubble.left.and.bubble.right")
                        .xauXatSettingsField()
                        .contentShape(Rectangle())
                }
                .accessibilityIdentifier("account.support.open")
            } footer: {
                Text("Experimenta a conversa de apoio local. Nenhuma mensagem chega à equipa.")
            }
            XauXatSettingsSection {
                VStack(alignment: .leading, spacing: 12) {
                    Text("No XauXat, a equipa vê o nome e a fotografia do perfil escolhido e as mensagens que enviares nesta conversa.")
                    Text("Ao abrir o apoio, não anexas contactos, mensagens, ficheiros, histórico, chaves ou identificadores do dispositivo.")
                    Text("O bloqueio de um contacto é uma ação independente.")
                }.xauXatSettingsField()
            } header: { Text("O que partilhas") }
            XauXatSettingsSection {
                Text("As denúncias feitas dentro de um grupo destinam-se aos moderadores desse grupo. Não são encaminhadas automaticamente para o apoio.")
                    .xauXatSettingsField()
            } header: { Text("Denúncias em grupos") }
            XauXatSettingsSection {
                Text("Não envies palavras-passe, chaves de recuperação ou históricos completos. O apoio não é um serviço de emergência.")
                    .xauXatSettingsField()
            } header: { Text("Privacidade") }
        }
        .navigationBarHidden(false)
        .navigationTitle("Apoio e segurança")
        .sheet(isPresented: $showingConversation) {
            AccountSupportPreview()
        }
    }
}

private struct AccountSupportPreview: View {
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var messages: [String] = []

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                Text("Demonstração local. Ao fechar, os exemplos são apagados.")
                    .font(.footnote).foregroundColor(.secondary).padding()
                ScrollView {
                    VStack(alignment: .trailing) {
                        ForEach(messages.indices, id: \.self) { index in
                            Text(messages[index])
                                .padding(12)
                                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 15))
                                .frame(maxWidth: .infinity, alignment: .trailing)
                        }
                    }.padding()
                }
                .frame(maxWidth: .infinity)
                .background {
                    GeometryReader { area in
                        Image("xauxat-chat-wallpaper").resizable().scaledToFill()
                            .frame(width: area.size.width, height: area.size.height).clipped()
                    }
                }
                HStack {
                    TextField("Mensagem fictícia", text: $text)
                        .textFieldStyle(.roundedBorder)
                    Button {
                        messages.append(text)
                        text = ""
                    } label: {
                        Image(systemName: "arrow.up.circle.fill").font(.title)
                    }
                    .disabled(text.allSatisfy(\.isWhitespace))
                    .accessibilityLabel("Simular envio")
                }.padding()
            }
            .navigationTitle("Apoio do XauXat")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fechar") { dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}
