// UserSettings/XauXatSupportView.swift · XauXat 0.0.1 8d263036. See ios/NOTICE.md.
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
        Group {
            if origin == .help {
                page
            } else {
                NavigationView { page }
                    .navigationViewStyle(.stack)
            }
        }
        .tint(palette.ink)
        .onChange(of: profile.slotID) { _ in destination = nil; dismiss() }
    }

    private var page: some View {
        XauXatSettingsPage {
            if origin != .help {
                XauXatSettingsSection {
                    VStack(alignment: .leading, spacing: 12) {
                        if origin == .moderator {
                            Text("O autor pode ver as denúncias enviadas aos moderadores do grupo. Podes contactar o apoio do XauXat em separado.")
                        }
                        Text("Ainda não enviaste nenhuma denúncia. Abre a conversa com o apoio, descreve o que aconteceu e escolhe o que queres partilhar.")
                    }
                    .xauXatSettingsField()
                } header: { Text("A tua denúncia") }
            }
            XauXatSettingsSection {
                Button(action: open) {
                    Label("Contactar o apoio do XauXat", systemImage: "bubble.left.and.bubble.right")
                        .xauXatSettingsField()
                        .contentShape(Rectangle())
                }
                .accessibilityIdentifier("support.connect")
                .disabled(SupportContact.address == nil || directory.access == nil || directory.restoring)
            } footer: {
                Text("O apoio responde numa conversa privada. Podes voltar a abri-la em Conversas.")
            }
            XauXatSettingsSection {
                VStack(alignment: .leading, spacing: 12) {
                    Text("A equipa vê o nome e a fotografia que escolheres ao ligar-te e as mensagens que enviares na conversa de apoio.")
                    Text("Ao abrir o apoio, os nomes de outros contactos, as mensagens, os ficheiros e os dados do dispositivo ficam de fora. Escreve a tua denúncia na conversa e envia apenas o que escolheres.")
                    Text("Bloquear um contacto é uma ação independente e não exige uma denúncia.")
                }
                .xauXatSettingsField()
            } header: { Text("O que partilhas") }
            if origin == .help {
                XauXatSettingsSection {
                    Text("As denúncias feitas dentro de um grupo vão para os moderadores desse grupo. O apoio não as recebe automaticamente.")
                        .xauXatSettingsField()
                } header: { Text("Denúncias nos grupos") }
            }
            XauXatSettingsSection {
                VStack(alignment: .leading, spacing: 12) {
                    Text("A equipa de apoio pode ler o que lhe enviares. Podes pedir a eliminação dos teus dados na própria conversa de apoio. A tua cópia é gerida neste dispositivo.")
                    Text("O apoio é prestado por uma pessoa. Evita palavras-passe, chaves de recuperação e históricos completos. Este serviço não se destina a emergências.")
                }
                .xauXatSettingsField()
            } header: { Text("Privacidade do apoio") }
            if SupportContact.address == nil || directory.access == nil {
                XauXatSettingsFooter { Text("O contacto oficial de apoio não está configurado nesta versão. Podes enviar feedback no TestFlight.") }
            }
        }
        .buttonStyle(.plain)
        .navigationBarHidden(false)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                if origin != .help { Button("Fechar") { dismiss() } }
            }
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
