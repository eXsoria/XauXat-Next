// Protected one-use invitation of XauXat 370, NewChatView.swift.
// Only the sealed outer URL can reach the renderer and share sheet.
// InviteView, NewChatView.swift, eXsoria/XauXat 8d263036. AGPL-3.0-only.
import SwiftUI

@MainActor
struct XauIssuedInvite: View {
    let request: XauInviteGuard.Outbound
    @ObservedObject var chat: PairedConversation
    let code: String?
    @EnvironmentObject private var profile: XauProfile
    @Environment(\.scenePhase) private var scene
    @Environment(\.colorScheme) private var scheme
    private var palette: XauXatPalette { XauXatPalette(scheme) }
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
                if let code, request.requiresCode {
                    XauXatSettingsCard(palette: palette) {
                        Button {
                            showingCode = true
                        } label: {
                            Label("Mostrar código de convite", systemImage: "key")
                                .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
                                .padding(.horizontal, 16)
                        }
                        .accessibilityIdentifier("invite.code.reveal")
                        .alert("Código de convite", isPresented: $showingCode) {
                            Button("Copiar código") {
                                copy(code, kind: "code")
                            }
                            .accessibilityIdentifier("invite.code.copyCode")
                            Button("Concluído", role: .cancel) {}
                        } message: {
                            if current { Text(verbatim: code) }
                        }
                    }
                    XauXatSettingsFooter {
                        Text(copied == "code" ? "Código copiado. Partilha-o em separado."
                             : "Partilha o código em separado. Só fica disponível até fechares este ecrã.")
                    }
                } else if request.requiresCode {
                    Text("Usa o código que guardaste ao criar este convite. Se o perdeste, cancela o convite e cria outro.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                XauInvitationImage(link: share.link, palette: palette)
                Button(copied == "link" ? "Link copiado" : "Copiar link") {
                    copy(share.link, kind: "link")
                }.accessibilityIdentifier("invite.code.copyLink")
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
