// Adaptado do XauXat 141caa446 (build 368), apps/ios/Shared/Views/XauXatHomeView.swift.
// Formatação baseada em UserSettings/MarkdownHelp.swift (© 2022 SimpleX Chat, Evgeny).
// 2026-12-22 · Estado observado no Next, sem diagnósticos fictícios. Ver ios/LICENSE.reference.
import SwiftUI
import UIKit

// XauXat 0.0.1 · 8d263036 · apps/ios/Shared/Views/XauXatHomeView.swift · AGPLv3.
@MainActor
struct XauSettingsConnection: View {
    @ObservedObject var directory: XauConversations
    @ObservedObject private var groups: XauGroups
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scene
    @State private var attempt: UUID?
    @State private var copied = false
    @State private var result: ConnectionCheck = .unverified
    private var palette: XauXatPalette { XauXatPalette(scheme) }

    init(directory: XauConversations) {
        self.directory = directory
        self.groups = directory.groups
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text("O XauXat usa a ligação Tor integrada para contactar os servidores de mensagens.")
                    .font(.system(size: 15, weight: .regular, design: .default))
                    .foregroundStyle(palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                XauXatSettingsCard(palette: palette) {
                    statusRow("Tor integrado", value: directory.connected ? "Ligado" : "Sem ligação",
                                     ready: directory.connected)
                    statusRow("Configuração das mensagens",
                                     value: directory.access == nil ? "Indisponível" : "Tor", ready: directory.access != nil)
                    statusRow("Última verificação", value: result.title, ready: result == .responded)
                }
                Button { result = .checking; copied = false; attempt = UUID() } label: {
                    HStack(spacing: 10) {
                        if attempt != nil { ProgressView().tint(palette.ivoryInk) }
                        Text(attempt == nil ? "Verificar ligação privada" : "A verificar ligação")
                            .font(.system(size: 14, weight: .bold, design: .default))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundStyle(palette.ivoryInk)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(palette.ivory)
                    .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                }
                .disabled(attempt != nil || directory.restoring || directory.access == nil ||
                          groups.owner == nil || groups.opening || scene != .active)
                .accessibilityIdentifier("privateConnection.check")
                if let message = result.message {
                    Text(verbatim: message).font(.system(size: 12, weight: .regular, design: .default))
                        .foregroundStyle(result == .responded || result == .checking ? palette.muted : palette.danger)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("privateConnection.result")
                }
                XauXatSettingsCard(palette: palette) {
                    NavigationLink {
                        XauRelayDetails(access: directory.access)
                    } label: {
                        XauXatSettingsRow(palette: palette, symbol: "point.3.connected.trianglepath.dotted",
                                          title: "Servidor intermédio de mensagens", showSeparator: false)
                    }
                    .accessibilityIdentifier("privateConnection.smpRelay")
                }
                Text("As mensagens usam sempre um servidor intermédio através do Tor. Esta opção é fixa para todos os perfis nesta instalação.")
                    .font(.system(size: 12, weight: .regular, design: .default))
                    .foregroundStyle(palette.muted)
                    .fixedSize(horizontal: false, vertical: true)

                Text("A verificação pede uma resposta a um servidor de mensagens pelo Tor. Não confirma a entrega de mensagens nem testa o áudio das chamadas.")
                    .font(.system(size: 12, weight: .regular, design: .default))
                    .foregroundStyle(palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Button(copied ? "Diagnóstico copiado" : "Copiar diagnóstico da ligação", action: copy)
                    .font(.system(size: 14, weight: .bold, design: .default)).foregroundStyle(palette.ink)
                    .frame(minHeight: 44)
                    .disabled(scene != .active)
                Text("Copia apenas o estado da ligação e o resultado do teste, sem mensagens, contactos, endereços ou chaves.")
                    .font(.system(size: 12, weight: .regular, design: .default))
                    .foregroundStyle(palette.muted)
            }
            .padding(22)
        }
        .background(palette.background.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .buttonStyle(.plain)
        .navigationBarHidden(false)
        .navigationTitle("Ligação privada")
        .task(id: attempt) {
            guard let started = attempt, let owner = groups.owner else { return }
            let next: ConnectionCheck
            do {
                try await groups.checkMessagingServer(for: owner)
                next = .responded
            } catch {
                next = ConnectionCheck.failure(error)
            }
            guard !Task.isCancelled, attempt == started, scene == .active, groups.owner == owner else { return }
            result = next
            attempt = nil
            copied = false
        }
        .onChange(of: scene) { if $0 != .active { reset() } }
        .onChange(of: groups.owner) { _ in reset() }
        .onDisappear { if attempt != nil { reset() } }
    }

    private func statusRow(_ title: LocalizedStringKey, value: String, ready: Bool) -> some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.system(size: 14, weight: .regular, design: .default))
                .foregroundStyle(palette.ink)
            Spacer()
            Text(verbatim: value)
                .font(.system(size: 12, weight: .bold, design: .default))
                .foregroundStyle(ready ? palette.success : palette.muted)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 59)
        .overlay(alignment: .bottom) {
            Rectangle().fill(palette.line).frame(height: 1).padding(.leading, 16)
        }
        .accessibilityElement(children: .combine)
    }

    private func reset() { attempt = nil; copied = false; result = .unverified }

    private func copy() {
        guard scene == .active else { return }
        let value = result.report(connected: directory.connected, configured: directory.access != nil)
        UIPasteboard.general.setItems([["public.utf8-plain-text": value]], options: [
            .localOnly: true, .expirationDate: Date().addingTimeInterval(120)
        ])
        copied = true
    }
}

private struct XauRelayDetails: View {
    let access: PairedAccess?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = XauXatPalette(scheme)
        XauXatSettingsPage(spacing: 22) {
            XauXatSettingsCard(palette: palette) {
                XauSettingsValue(title: "Servidor intermédio", value: "Obrigatório", ready: access != nil)
                XauSettingsValue(title: "Ligação", value: "Tor · onion")
                if let access {
                    XauSettingsValue(title: "Servidores de mensagens", value: String(access.messagingServerCount))
                    if let name = access.operatorName { XauSettingsValue(title: "Operador", value: name) }
                }
            }
            Text("O envio passa por um servidor diferente do servidor de destino. Se nenhum intermediário estiver disponível, a mensagem fica na fila para uma nova tentativa.")
                .font(.footnote).foregroundStyle(palette.muted)
        }
        .navigationTitle("Servidor intermédio de mensagens")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct XauSettingsHelp: View {
    @Environment(\.colorScheme) private var scheme
    @State private var support = false
    private var palette: XauXatPalette { XauXatPalette(scheme) }

    var body: some View {
        XauXatSettingsPage(spacing: 0) {
            Text("Ajuda com o XauXat")
                .font(.title.weight(.bold))
                .foregroundStyle(palette.ink)
                .padding(.bottom, 8)
                .accessibilityAddTraits(.isHeader)
            Text("Cria ligações privadas, troca mensagens e mantém o controlo dos teus dados locais.")
                .font(.footnote)
                .foregroundStyle(palette.muted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 30)
            XauXatSectionTitle("INICIAR UMA CONVERSA", palette: palette)
            XauXatSettingsCard(palette: palette) {
                step("01", "Abre o menu +", "Usa o botão no topo de Conversas ou Contactos.")
                step("02", "Escolhe como te ligar", "Cria um código QR privado, lê um código ou escolhe uma imagem QR da fototeca.")
                step("03", "Partilha em privado", "Partilha convites QR apenas com quem queres contactar.")
            }
            XauXatSectionTitle("FORMATAÇÃO DE MENSAGENS", palette: palette).padding(.top, 28)
            XauXatSettingsCard(palette: palette) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Escreve os sinais como nos exemplos. Toca nos pontos para mostrar ou ocultar o texto.")
                        .font(.subheadline.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, 8)
                    format("*negrito*", Text("negrito").bold(), "Negrito entre asteriscos")
                    format("_itálico_", Text("itálico").italic(), "Itálico entre traços inferiores")
                    format("~rasurado~", Text("rasurado").strikethrough(), "Rasurado entre sinais de til")
                    format("`a + b`", Text("a + b").font(.body.monospaced()), "Código entre acentos graves")
                    format("!1 cor!", Text("cor").foregroundColor(.red), "Vermelho com ponto de exclamação, 1, espaço, texto e ponto de exclamação")
                    XauSettingsPair {
                        Text(verbatim: "#segredo#").font(.body.monospaced())
                            .accessibilityLabel("Texto oculto entre cardinais")
                    } value: {
                        XauMessageLinks(text: "#segredo#", allowsLinks: false)
                    }
                    Text("Ocultar texto só muda a apresentação. O texto original continua disponível ao copiar, editar ou reencaminhar. Para restringir o acesso, usa Proteger com código.")
                        .font(.footnote).foregroundStyle(palette.muted)
                }
                .foregroundStyle(palette.ink)
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            XauXatSectionTitle("APOIO E SEGURANÇA", palette: palette).padding(.top, 28)
            XauXatSettingsCard(palette: palette) {
                Button { support = true } label: {
                    XauXatSettingsRow(palette: palette, symbol: "bubble.left.and.bubble.right",
                                      title: "Contactar o apoio do XauXat", showSeparator: false)
                }
                .accessibilityIdentifier("account.support")
            }
            XauXatSectionTitle("APOIO À BETA", palette: palette).padding(.top, 28)
            XauXatSettingsCard(palette: palette) {
                Text("Para obteres apoio na beta, abre o XauXat no TestFlight e escolhe Enviar feedback da beta.")
                    .font(.footnote)
                    .foregroundStyle(palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(16)
            }
        }
        .navigationBarHidden(false)
        .navigationTitle("Apoio do XauXat")
        .buttonStyle(.plain)
        .sheet(isPresented: $support) { XauSupport(origin: .help) }
    }

    private func format(_ syntax: String, _ example: Text, _ hint: LocalizedStringKey) -> some View {
        XauSettingsPair {
            Text(verbatim: syntax).font(.body.monospaced())
        } value: {
            example
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(hint)
    }

    private func step(_ number: String, _ title: LocalizedStringKey, _ detail: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Text(verbatim: number)
                .font(.caption.weight(.bold)).foregroundStyle(palette.muted)
                .fixedSize()
                .frame(minWidth: 24, alignment: .leading)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.subheadline.weight(.bold)).foregroundStyle(palette.ink)
                Text(detail).font(.caption).foregroundStyle(palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct XauSettingsAbout: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scene
    @State private var copied = false
    private static let release = XauAppRelease()
    static var version: String? { release.version }

    var body: some View {
        let palette = XauXatPalette(scheme)
        XauXatSettingsPage(spacing: 0) {
            VStack(spacing: 8) {
                XauXatMask(accent: palette.ivory, eyeColor: scheme == .dark ? .white : palette.ink)
                Text(verbatim: "xauxat")
                    .font(.custom("Courier", size: 25).weight(.bold))
                    .tracking(2.7).foregroundStyle(palette.ivory).offset(x: 2)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 34)
            XauXatSettingsCard(palette: palette) {
                XauSettingsValue(title: "Versão da aplicação", value: Self.version ?? "Desconhecida")
                XauSettingsValue(title: "Compilação", value: Self.release.build ?? "Desconhecida")
            }
            if let summary = Self.release.summary {
                Button {
                    guard scene == .active else { return }
                    UIPasteboard.general.setItems([["public.utf8-plain-text": summary]], options: [
                        .localOnly: true, .expirationDate: Date().addingTimeInterval(120)
                    ])
                    copied = true
                } label: {
                    Label(copied ? "Versão copiada" : "Copiar versão e compilação", systemImage: "doc.on.doc")
                        .frame(minHeight: 44)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 12)
                .accessibilityValue(Text(verbatim: summary))
                .accessibilityIdentifier("account.copyVersion")
                .onChange(of: scene) { if $0 != .active { copied = false } }
            }
        }
        .navigationBarHidden(false)
        .navigationTitle("Acerca do XauXat")
    }
}

private struct XauSettingsValue: View {
    let title: LocalizedStringKey
    let value: String
    var ready = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = XauXatPalette(scheme)
        XauSettingsPair {
            Text(title).font(.subheadline).foregroundStyle(palette.ink)
        } value: {
            Text(verbatim: value).font(.caption.weight(.bold))
                .foregroundStyle(ready ? palette.success : palette.muted)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(minHeight: 59)
        .accessibilityElement(children: .combine)
    }
}
