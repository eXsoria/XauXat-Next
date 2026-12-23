// Protected one-use invitation of XauXat 370, NewChatView.swift.
// Only the sealed outer URL can reach the renderer and share sheet.
import SwiftUI

@MainActor
struct XauIssuedInvite: View {
    let request: XauInviteGuard.Outbound
    @ObservedObject var chat: PairedConversation
    let code: String?
    @EnvironmentObject private var profile: XauProfile
    @Environment(\.scenePhase) private var scene
    @State private var share: XauInviteGuard.Share?
    @State private var failed = false
    @State private var permit: ProfilePermit?
    @State private var copied: String?
    @State private var showingCode = false

    private var current: Bool {
        scene == .active && profile.slotID == request.owner &&
            chat.outboundInvitation() == request && (try? request.check()) != nil
    }

    var body: some View {
        VStack(spacing: 16) {
            if current, let share {
                if request.requiresCode {
                    Label("Convite com código", systemImage: "lock.fill").font(.headline)
                } else {
                    Text("Partilha este código QR de utilização única").font(.footnote)
                }
                if showingCode, let code {
                    Text("Partilha o código em separado. Só aparece durante a criação.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Text(verbatim: code).font(.title3.monospaced().bold())
                    Button(copied == "code" ? "Código copiado" : "Copiar código") {
                        copy(code, kind: "code")
                    }.accessibilityIdentifier("invite.code.copyCode")
                    Button("Voltar ao QR") { showingCode = false }
                } else {
                    XauInviteCode(link: share.link)
                        .padding()
                        .background(Color(uiColor: .secondarySystemGroupedBackground),
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    Button(copied == "link" ? "Link copiado" : "Copiar link") {
                        copy(share.link, kind: "link")
                    }.accessibilityIdentifier("invite.code.copyLink")
                    if code != nil {
                        Button("Mostrar código de convite") { showingCode = true }
                            .accessibilityIdentifier("invite.code.reveal")
                    } else if request.requiresCode {
                        Text("Usa o código que guardaste ao criar este convite. Se o perdeste, cancela o convite e cria outro.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            } else if failed {
                Text("Não foi possível abrir o QR protegido. Cancela este convite e cria outro.")
                    .foregroundStyle(.secondary)
            } else if current {
                ProgressView("A preparar o convite…")
            }
        }
        .multilineTextAlignment(.center)
        .privacySensitive()
        .transaction { $0.disablesAnimations = true }
        .onChange(of: scene) { if $0 != .active { showingCode = false } }
        .task(id: request.material) {
            guard current else { return }
            let active = ProfilePermit()
            permit?.revoke()
            permit = active
            showingCode = false
            share = nil
            failed = false
            do {
                let value = try await XauInviteAccess.shared.share(request, code: code, permit: active)
                guard !Task.isCancelled, current, active === permit else { return }
                share = value
            } catch {
                if !Task.isCancelled, current, active === permit { failed = true }
            }
        }
        .onDisappear {
            permit?.revoke()
            permit = nil
            showingCode = false
            copied = nil
            share = nil
        }
    }

    private func copy(_ text: String, kind: String) {
        guard current else { return }
        let limit = Date().addingTimeInterval(300)
        let end = request.expiresAt.map { Date(timeIntervalSince1970: Double($0)) } ?? limit
        UIPasteboard.general.setItems([["public.utf8-plain-text": text]],
                                      options: [.localOnly: true, .expirationDate: min(limit, end)])
        copied = kind
    }
}
