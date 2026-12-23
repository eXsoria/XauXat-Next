// User-controlled support handoff from XauXat 370. See ios/NOTICE.md.
import SwiftUI

struct XauSupport: View {
    enum Origin { case help, contact, message, moderator }
    let origin: Origin
    @EnvironmentObject private var directory: XauConversations
    @EnvironmentObject private var profile: XauProfile
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scene
    @Environment(\.dismiss) private var dismiss
    @State private var destination: Destination?
    @State private var atCapacity = false
    private var palette: XauXatPalette { XauXatPalette(scheme) }

    private struct Destination: Identifiable {
        let id = UUID()
        let owner: UUID
        let chat: PairedConversation
        let resume: Bool
        let invitation: String?
    }

    private var title: String {
        switch origin {
        case .help: "Apoio e segurança"
        case .contact: "Denunciar contacto"
        case .message: "Denunciar mensagem"
        case .moderator: "Contactar o apoio"
        }
    }

    var body: some View {
        NavigationView {
            XauXatSettingsPage(spacing: 0) {
                if origin != .help {
                    XauXatSectionTitle("A TUA DENÚNCIA", palette: palette)
                    block {
                        if origin == .moderator {
                            Text("Uma denúncia aos moderadores do grupo pode ficar visível para o autor. Aqui contactas o apoio em separado.")
                        }
                        Text("Ainda não enviaste nenhuma denúncia. Abre a conversa com o apoio, descreve o que aconteceu e escolhe o que queres partilhar.")
                    }
                }
                XauXatSettingsCard(palette: palette) {
                    Button(action: open) {
                        XauXatSettingsRow(palette: palette, symbol: "bubble.left.and.bubble.right",
                                          title: "Contactar o apoio do XauXat", showSeparator: false)
                    }
                    .accessibilityIdentifier("support.connect")
                    .disabled(SupportContact.address == nil || directory.access == nil || directory.restoring)
                }
                if SupportContact.address == nil || directory.access == nil {
                    Text("O contacto oficial de apoio não está configurado nesta versão. Podes enviar feedback no TestFlight.")
                        .font(.footnote).foregroundStyle(palette.muted).padding(.top, 10)
                } else {
                    Text("O apoio responde numa conversa privada. Podes voltar a abri-la em Conversas.")
                        .font(.footnote).foregroundStyle(palette.muted).padding(.top, 10)
                }
                XauXatSectionTitle("O QUE PARTILHAS", palette: palette).padding(.top, 26)
                block {
                    Text("A equipa vê o nome e a fotografia que escolheres ao ligar-te e as mensagens que enviares na conversa de apoio.")
                    Text("Ao abrir o apoio, os nomes de outros contactos, as mensagens, os ficheiros e os dados do dispositivo ficam de fora. Bloquear um contacto é uma ação independente.")
                    Text("Podes contactar os moderadores de um grupo em separado. O apoio não recebe automaticamente essas denúncias.")
                }
                XauXatSectionTitle("PRIVACIDADE", palette: palette)
                block {
                    Text("O apoio é prestado por uma pessoa. Envia apenas o que for necessário. Evita palavras-passe, chaves de recuperação e históricos completos.")
                    Text("Podes pedir a eliminação dos teus dados na própria conversa de apoio. A tua cópia é gerida neste dispositivo.")
                }
            }
            .buttonStyle(.plain)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Fechar") { dismiss() } }
            }
            .alert("Limite de conversas", isPresented: $atCapacity) {
                Button("OK", role: .cancel) {}
            } message: { Text("Liberta espaço cancelando um convite pendente e volta a tentar.") }
            .sheet(item: $destination) { target in
                if profile.slotID == target.owner, let name = profile.name {
                    if target.resume {
                        NavigationView {
                            XauXatConversationView(chat: target.chat)
                                .toolbar {
                                    ToolbarItem(placement: .navigationBarLeading) {
                                        Button("Fechar") { destination = nil }
                                    }
                                }
                        }
                        .navigationViewStyle(.stack)
                    } else {
                        XauNewChat(name: name, chat: target.chat, directory: directory,
                                   scan: false, invitation: target.invitation) { destination = nil }
                            .task(id: scene) {
                                guard scene == .active, profile.slotID == target.owner else { return }
                                await directory.prepare(target.chat, profile: profile)
                            }
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
        .tint(palette.ink)
        .onChange(of: profile.slotID) { _ in destination = nil; dismiss() }
    }

    private func block<Content: View>(@ViewBuilder _ content: @escaping () -> Content) -> some View {
        XauXatSettingsCard(palette: palette) {
            VStack(alignment: .leading, spacing: 12, content: content)
                .font(.subheadline).foregroundStyle(palette.ink)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading).padding(16)
        }
        .padding(.bottom, 22)
    }

    private func open() {
        guard scene == .active, let owner = profile.slotID, profile.name != nil, destination == nil,
              !directory.restoring, directory.access != nil, let address = SupportContact.address else { return }
        if let chat = directory.sessions.first(where: { $0.isSupport(for: owner) }) {
            destination = Destination(owner: owner, chat: chat, resume: chat.snapshot?.phase.hasHistory == true,
                                      invitation: nil)
            return
        }
        guard let chat = directory.available() else { atCapacity = true; return }
        destination = Destination(owner: owner, chat: chat, resume: false, invitation: address)
    }
}
