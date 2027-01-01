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

// XauXat 0.0.1 · 8d263036 · apps/ios/Shared/Views/XauXatHomeView.swift · AGPLv3.
private struct XauXatHelpStep: View {
    let palette: XauXatPalette
    let number: String
    let title: LocalizedStringKey
    let detail: LocalizedStringKey

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Text(number)
                .font(.system(size: 12, weight: .bold, design: .default))
                .foregroundStyle(palette.muted)
                .frame(width: 24, alignment: .leading)

            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.system(size: 14, weight: .bold, design: .default))
                    .foregroundStyle(palette.ink)
                Text(detail)
                    .font(.system(size: 12, weight: .regular, design: .default))
                    .foregroundStyle(palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct XauMarkdownHelp: View {
    @Environment(\.colorScheme) private var colorScheme

    private var colorExample: Text {
        let start = Text("cor").foregroundColor(.red) + Text(verbatim: " (")
        let first = color("1", .red) + color("2", .green) + color("3", .blue)
        let last = color("4", .yellow) + color("5", .cyan) + Text("6").foregroundColor(Color(uiColor: .magenta))
        return start + first + last + Text(verbatim: ")")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Podes usar Markdown para formatar mensagens.")
                .padding(.bottom)
            mdFormat("*negrito*", Text("negrito").bold())
            mdFormat("_itálico_", Text("itálico").italic())
            mdFormat("~rasurado~", Text("rasurado").strikethrough())
            mdFormat("`a + b`", Text("`a + b`").font(.body.monospaced()))
            mdFormat("!1 cor!", colorExample)
            HStack {
                Text(verbatim: "#segredo#").frame(width: 120, alignment: .leading)
                XauMessageLinks(text: "#segredo#", allowsLinks: false)
                Text("(pode ser copiado)")
            }
            .textSelection(.enabled)
            Text("Ocultar texto só muda a apresentação. Para restringir o acesso, usa Proteger com código.")
                .font(.footnote).foregroundStyle(XauXatPalette(colorScheme).muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private func mdFormat(_ format: String, _ example: Text) -> some View {
    HStack {
        Text(verbatim: format).frame(width: 120, alignment: .leading)
        example
    }
}

private func color(_ s: String, _ c: Color) -> Text {
    Text(s).foregroundColor(c) + Text(verbatim: ", ")
}

struct XauSettingsHelp: View {
    @Environment(\.colorScheme) private var colorScheme

    private var palette: XauXatPalette { XauXatPalette(colorScheme) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Ajuda com o XauXat")
                    .font(.system(size: 26, weight: .bold, design: .default))
                    .foregroundStyle(palette.ink)
                    .padding(.bottom, 8)
                    .accessibilityAddTraits(.isHeader)

                Text("Cria ligações privadas, troca mensagens e mantém o controlo dos teus dados locais.")
                    .font(.system(size: 13, weight: .regular, design: .default))
                    .foregroundStyle(palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 30)

                XauXatSectionTitle("INICIAR UMA CONVERSA", palette: palette)
                XauXatSettingsCard(palette: palette) {
                    XauXatHelpStep(
                        palette: palette,
                        number: "01",
                        title: "Abre o menu +",
                        detail: "Usa o botão no topo de Conversas ou Contactos."
                    )
                    XauXatHelpStep(
                        palette: palette,
                        number: "02",
                        title: "Escolhe como te ligar",
                        detail: "Cria um código QR privado, lê um código ou escolhe uma imagem QR da fototeca."
                    )
                    XauXatHelpStep(
                        palette: palette,
                        number: "03",
                        title: "Partilha em privado",
                        detail: "Partilha convites QR apenas com quem queres contactar."
                    )
                }

                XauXatSectionTitle("FORMATAÇÃO DE MENSAGENS", palette: palette)
                    .padding(.top, 28)
                XauXatSettingsCard(palette: palette) {
                    XauMarkdownHelp()
                        .foregroundStyle(palette.ink)
                        .padding(16)
                }

                XauXatSectionTitle("APOIO E SEGURANÇA", palette: palette)
                    .padding(.top, 28)
                XauXatSettingsCard(palette: palette) {
                    NavigationLink { XauSupport(origin: .help) } label: {
                        XauXatSettingsRow(palette: palette, symbol: "bubble.left.and.bubble.right", title: "Contactar o apoio do XauXat", showSeparator: false)
                    }
                    .accessibilityIdentifier("account.support")
                }

                XauXatSectionTitle("APOIO À BETA", palette: palette)
                    .padding(.top, 28)
                XauXatSettingsCard(palette: palette) {
                    Text("Para obteres apoio na beta, abre o XauXat no TestFlight e escolhe Enviar feedback da beta.")
                        .font(.system(size: 13, weight: .regular, design: .default))
                        .foregroundStyle(palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(16)
                }
            }
            .padding(22)
        }
        .background(palette.background.ignoresSafeArea())
        .navigationBarHidden(false)
        .navigationTitle("Apoio do XauXat")
        .navigationBarTitleDisplayMode(.inline)
        .buttonStyle(.plain)
    }
}

struct XauSettingsAbout: View {
    // XauXat 0.0.1 · 8d263036 · apps/ios/Shared/Views/XauXatHomeView.swift · AGPLv3.
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scene
    @State private var copied = false
    private static let release = XauAppRelease()
    static var version: String? { release.version }

    var body: some View {
        let palette = XauXatPalette(scheme)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                XauXatAboutAnimatedLogo()
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 34)

                XauXatSettingsCard(palette: palette) {
                    XauXatValueRow(palette: palette, title: "Versão da aplicação", value: Self.version ?? "Desconhecida")
                    XauXatValueRow(palette: palette, title: "Compilação", value: Self.release.build ?? "Desconhecida")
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
            .padding(22)
        }
        .background(palette.background.ignoresSafeArea())
        .navigationBarHidden(false)
        .navigationTitle("Acerca do XauXat")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct XauXatAboutAnimatedLogo: View {
    @Environment(\.colorScheme) private var colorScheme

    @State private var gazeX: CGFloat = 0
    @State private var gazeY: CGFloat = 0
    @State private var blinking = false
    @Environment(\.scenePhase) private var scene
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let champagne = Color(
        red: 222 / 255,
        green: 206 / 255,
        blue: 175 / 255
    )

    private var accent: Color {
        colorScheme == .dark
            ? champagne
            : Color(
                red: 23 / 255,
                green: 19 / 255,
                blue: 14 / 255
            )
    }

    private var eyeColor: Color {
        colorScheme == .dark
            ? Color.white
            : Color(
                red: 23 / 255,
                green: 19 / 255,
                blue: 14 / 255
            )
    }

    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                HStack(spacing: 39) {
                    eye
                        .offset(
                            x: adjustedLeftEyeX,
                            y: gazeY
                        )

                    eye
                        .offset(
                            x: adjustedRightEyeX,
                            y: gazeY
                        )
                }
                .offset(y: -2)

                Image("xauxat-mask")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(accent)
                    .frame(width: 132, height: 104)
            }
            .frame(width: 150, height: 116)

            Text(verbatim: "xauxat")
                .font(.custom("Courier", size: 25).weight(.bold))
                .tracking(2.7)
                .foregroundStyle(accent)
                .offset(x: 2)
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("XauXat")
        .task(id: scene == .active && !reduceMotion) {
            await startEyeAnimation()
        }
    }

    private var eye: some View {
        Capsule()
            .fill(eyeColor)
            .frame(
                width: 9,
                height: blinking ? 2 : 9
            )
    }

    private var adjustedLeftEyeX: CGFloat {
        gazeX > 0 ? gazeX * 0.72 : gazeX
    }

    private var adjustedRightEyeX: CGFloat {
        gazeX < 0 ? gazeX * 0.72 : gazeX
    }

    @MainActor
    private func startEyeAnimation() async {
        gazeX = 0
        gazeY = 0
        blinking = false
        guard scene == .active, !reduceMotion else { return }
        var startsLeft = true

        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 900_000_000)
            if Task.isCancelled { break }

            await blink()
            if Task.isCancelled { break }

            try? await Task.sleep(nanoseconds: 1_250_000_000)
            if Task.isCancelled { break }

            let firstX: CGFloat = startsLeft ? -4.5 : 4.5
            let secondX: CGFloat = startsLeft ? 4.5 : -4.5

            withAnimation(.easeInOut(duration: 0.42)) {
                gazeX = firstX
                gazeY = 0
            }

            try? await Task.sleep(nanoseconds: 1_050_000_000)
            if Task.isCancelled { break }

            withAnimation(.easeInOut(duration: 0.50)) {
                gazeX = secondX
                gazeY = 0
            }

            try? await Task.sleep(nanoseconds: 1_150_000_000)
            if Task.isCancelled { break }

            withAnimation(.easeInOut(duration: 0.42)) {
                gazeX = 0
                gazeY = 0
            }

            try? await Task.sleep(nanoseconds: 650_000_000)
            if Task.isCancelled { break }

            await blink()
            startsLeft.toggle()

            try? await Task.sleep(nanoseconds: 1_600_000_000)
        }
    }

    @MainActor
    private func blink() async {
        withAnimation(.easeIn(duration: 0.08)) {
            blinking = true
        }

        try? await Task.sleep(nanoseconds: 115_000_000)
        if Task.isCancelled { return }

        withAnimation(.easeOut(duration: 0.10)) {
            blinking = false
        }
    }
}

private struct XauXatValueRow: View {
    let palette: XauXatPalette
    let title: LocalizedStringKey
    let value: String
    var showSeparator: Bool = true

    var body: some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.system(size: 14, weight: .regular, design: .default))
                .foregroundStyle(palette.ink)
            Spacer(minLength: 12)
            Text(value)
                .font(.system(size: 12, weight: .bold, design: .default))
                .foregroundStyle(palette.muted)
                .lineLimit(1)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 59)
        .overlay(alignment: .bottom) {
            if showSeparator {
                Rectangle().fill(palette.line).frame(height: 1).padding(.leading, 16)
            }
        }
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
