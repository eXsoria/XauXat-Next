// Adaptado do XauXat 141caa446 (build 368), apps/ios/Shared/Views/XauXatHomeView.swift.
// Formatação baseada em UserSettings/MarkdownHelp.swift (© 2022 SimpleX Chat, Evgeny).
// 2026-12-22 · Estado observado no Next, sem diagnósticos fictícios. Ver ios/LICENSE.reference.
import SwiftUI

@MainActor
struct XauSettingsConnection: View {
    @ObservedObject var directory: XauConversations
    @Environment(\.colorScheme) private var scheme
    @State private var unavailable = false
    private var palette: XauXatPalette { XauXatPalette(scheme) }

    var body: some View {
        XauXatSettingsPage(spacing: 22) {
            Text("O XauXat usa a ligação Tor integrada para contactar os servidores de mensagens.")
                .font(.system(size: 15))
                .foregroundStyle(palette.muted)
                .fixedSize(horizontal: false, vertical: true)
            XauXatSettingsCard(palette: palette) {
                XauSettingsValue(title: "Tor integrado", value: directory.connected ? "Ligado" : "Sem ligação",
                                 ready: directory.connected)
                XauSettingsValue(title: "Configuração das mensagens",
                                 value: directory.access == nil ? "Indisponível" : "Tor")
                XauSettingsValue(title: "Última verificação", value: "Por verificar")
            }
            Button { unavailable = true } label: {
                Text("Verificar ligação")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(palette.ivoryInk)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(palette.ivory)
                    .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            }
            .accessibilityIdentifier("privateConnection.check")
            XauXatSettingsCard(palette: palette) {
                Button { unavailable = true } label: {
                    XauXatSettingsRow(palette: palette, symbol: "point.3.connected.trianglepath.dotted",
                                      title: "Servidor intermédio de mensagens", showSeparator: false)
                }
                .accessibilityIdentifier("privateConnection.smpRelay")
            }
            Text("O estado da ligação Tor por si só não confirma a entrega de mensagens.")
                .font(.system(size: 12)).foregroundStyle(palette.muted)
                .fixedSize(horizontal: false, vertical: true)
            Button("Copiar diagnóstico da ligação") { unavailable = true }
                .font(.system(size: 14, weight: .bold)).foregroundStyle(palette.ink)
        }
        .buttonStyle(.plain)
        .navigationBarHidden(false)
        .navigationTitle("Ligação privada")
        .xauUnavailable($unavailable)
    }
}

struct XauSettingsHelp: View {
    @Environment(\.colorScheme) private var scheme
    @State private var unavailable = false
    private var palette: XauXatPalette { XauXatPalette(scheme) }

    var body: some View {
        XauXatSettingsPage(spacing: 0) {
            Text("Ajuda com o XauXat")
                .font(.system(size: 26, weight: .bold))
                .foregroundStyle(palette.ink)
                .padding(.bottom, 8)
            Text("Cria ligações privadas, troca mensagens e mantém o controlo dos teus dados locais.")
                .font(.system(size: 13))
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
                Button { unavailable = true } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("A formatação ainda não está disponível. Todas as mensagens ficam em texto simples, incluindo o texto entre sinais #.")
                            .font(.subheadline.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.bottom, 8)
                        format("*negrito*", Text("negrito").bold())
                        format("_itálico_", Text("itálico").italic())
                        format("~rasurado~", Text("rasurado").strikethrough())
                        format("`a + b`", Text("a + b").font(.body.monospaced()))
                        format("!1 cor!", Text("cor").foregroundColor(.red))
                        format("#segredo#", Text("segredo").foregroundColor(.clear).underline(color: palette.ink))
                    }
                    .foregroundStyle(palette.ink)
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
            }
            XauXatSectionTitle("APOIO E SEGURANÇA", palette: palette).padding(.top, 28)
            XauXatSettingsCard(palette: palette) {
                Button { unavailable = true } label: {
                    XauXatSettingsRow(palette: palette, symbol: "bubble.left.and.bubble.right",
                                      title: "Contactar o apoio do XauXat", showSeparator: false)
                }
                .accessibilityIdentifier("account.support")
            }
            XauXatSectionTitle("APOIO À BETA", palette: palette).padding(.top, 28)
            XauXatSettingsCard(palette: palette) {
                Text("Para obteres apoio na beta, abre o XauXat no TestFlight e escolhe Enviar feedback da beta.")
                    .font(.system(size: 13))
                    .foregroundStyle(palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(16)
            }
        }
        .navigationBarHidden(false)
        .navigationTitle("Apoio do XauXat")
        .buttonStyle(.plain)
        .xauUnavailable($unavailable)
    }

    private func format(_ syntax: String, _ example: Text) -> some View {
        HStack {
            Text(verbatim: syntax).frame(width: 120, alignment: .leading)
            example
        }
    }

    private func step(_ number: String, _ title: LocalizedStringKey, _ detail: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Text(verbatim: number)
                .font(.system(size: 12, weight: .bold)).foregroundStyle(palette.muted)
                .frame(width: 24, alignment: .leading)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.system(size: 14, weight: .bold)).foregroundStyle(palette.ink)
                Text(detail).font(.system(size: 12)).foregroundStyle(palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 15)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct XauSettingsAbout: View {
    @Environment(\.colorScheme) private var scheme
    static var version: String? {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String).map { "v\($0)" }
    }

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
                XauSettingsValue(title: "Build",
                                 value: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "Desconhecida")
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
        HStack(spacing: 12) {
            Text(title).font(.system(size: 14)).foregroundStyle(palette.ink)
            Spacer()
            Text(verbatim: value).font(.system(size: 12, weight: .bold))
                .foregroundStyle(ready ? palette.success : palette.muted)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 59)
        .accessibilityElement(children: .combine)
    }
}
