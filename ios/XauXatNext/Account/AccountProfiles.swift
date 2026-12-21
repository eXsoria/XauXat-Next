// Referência visual · eXsoria/XauXat 141caa446, UserProfilesView e XauXatAvatarEditor.
// 2026-12-21 · Perfis em memória. Entradas de imagem sintéticas. Ver ios/LICENSE.reference.
import SwiftUI
import UIKit

struct AccountAvatar: View {
    let profile: AccountProfile
    let size: CGFloat

    var body: some View {
        if let avatar = profile.avatar {
            Image(uiImage: avatar)
                .resizable().scaledToFill()
                .frame(width: size, height: size)
                .clipShape(Circle())
                .accessibilityHidden(true)
        } else {
            XauXatAvatar(name: profile.name, size: size)
        }
    }
}

struct AccountIdentities: View {
    @ObservedObject private var account = AccountSession.shared
    @Environment(\.colorScheme) private var scheme
    var managing = false
    @State private var search = ""
    @State private var protection: AccountProfile?
    @State private var adding = false
    @State private var target: AccountProfile?

    var body: some View {
        let palette = XauXatPalette(scheme)
        XauXatSettingsPage {
            SecureField("Palavra-passe do perfil", text: $search)
                .textInputAutocapitalization(.never).disableAutocorrection(true)
                .padding().background(palette.surface, in: RoundedRectangle(cornerRadius: 16))
                .accessibilityIdentifier("profiles.search")
            XauXatSettingsCard(palette: palette) {
                ForEach(account.profiles.filter { account.visible($0, query: search) }) { identity in
                    let selected = identity.id == account.currentID
                    Button {
                        if managing { protection = identity } else { target = identity }
                    } label: {
                        HStack(spacing: 14) {
                            AccountAvatar(profile: identity, size: 44)
                            Text(identity.name).foregroundStyle(palette.ink)
                            Spacer()
                            if managing {
                                Image(systemName: account.isProtected(identity.id) ? "lock.open" : "lock")
                            } else if selected {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(palette.success)
                            }
                        }
                        .padding(16).contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("identity.\(identity.name)")
                    .disabled(managing ? (!account.isProtected(identity.id) && account.visibleCount < 2) : selected)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
                if !managing { Button { adding = true } label: {
                    XauXatSettingsRow(palette: palette, symbol: "person.badge.plus", title: "Criar identidade", showSeparator: false)
                }
                .accessibilityIdentifier("account.create")
                }
            }
            if managing {
                Text("Mantém pelo menos uma identidade visível. Usa uma palavra-passe fictícia na pesquisa para ver os perfis protegidos. Esta simulação só existe durante a sessão.")
                    .font(.footnote).foregroundStyle(palette.muted)
            }
            Text("Cada identidade começa com os mesmos exemplos. As alterações ficam separadas durante a sessão.")
                .font(.footnote).foregroundStyle(palette.muted)
        }
        .buttonStyle(.plain)
        .navigationBarHidden(false)
        .navigationTitle(managing ? "Perfis protegidos" : "Identidades XauXat")
        .onDisappear { search = "" }
        .sheet(item: $protection) { item in
            ProfileProtection(profile: item) { search = "" }
        }
        .sheet(isPresented: $adding) {
            AccountProfileEditor(profile: AccountProfile(name: ""), creating: true)
        }
        .alert(item: $target) { identity in
            Alert(title: Text("Mudar para \(identity.name)?"),
                  message: Text("Voltas à lista de conversas desta identidade."),
                  primaryButton: .default(Text("Mudar")) { account.select(identity.id, example: search) },
                  secondaryButton: .cancel(Text("Cancelar")))
        }
    }
}

struct AccountProfileEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @ObservedObject private var account = AccountSession.shared
    @State private var draft: AccountProfile
    @State private var choosePicture = false
    @State private var sample: Sample?
    private let creating: Bool

    init(profile: AccountProfile, creating: Bool = false) {
        _draft = State(initialValue: profile)
        self.creating = creating
    }

    private var name: String { draft.name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSave: Bool { account.available(name, editing: draft.id) }

    var body: some View {
        let palette = XauXatPalette(scheme)
        NavigationView {
            XauXatSettingsPage {
                Button { choosePicture = true } label: {
                    VStack(spacing: 8) {
                        AccountAvatar(profile: draft, size: 110)
                        Text("Editar fotografia").font(.subheadline)
                    }
                    .frame(maxWidth: .infinity)
                }
                .accessibilityIdentifier("account.avatar")
                XauXatSettingsSection {
                    TextField("Nome a apresentar", text: $draft.name)
                        .disableAutocorrection(true)
                        .xauXatSettingsField()
                        .accessibilityIdentifier("account.name")
                    Divider()
                    TextField("Sobre mim", text: $draft.description)
                        .xauXatSettingsField()
                        .onChange(of: draft.description) { text in
                            if text.count > 140 { draft.description = String(text.prefix(140)) }
                        }
                } header: {
                    Text("Perfil")
                } footer: {
                    if !canSave && !name.isEmpty {
                        Text("Usa um nome diferente com até 50 caracteres.").foregroundStyle(palette.danger)
                    }
                    Text("Usa dados fictícios. Este perfil só existe nesta demonstração.")
                }
                XauXatPrimaryButton(label: creating ? "Criar identidade" : "Guardar", enabled: canSave) {
                    var updated = draft
                    updated.name = name
                    account.save(updated)
                    dismiss()
                }
                .accessibilityIdentifier("account.save")
            }
            .navigationTitle(creating ? "Nova identidade" : "O teu perfil")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
        .tint(palette.ink)
        .confirmationDialog("Editar com uma imagem de exemplo", isPresented: $choosePicture, titleVisibility: .visible) {
            Button("Fotografar · exemplo") { sample = .camera }
            Button("Escolher da galeria · exemplo") { sample = .library }
            Button("Colar fotografia · exemplo") { sample = .paste }
            if draft.avatar != nil {
                Button("Remover fotografia", role: .destructive) { draft.avatar = nil }
            }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Sem acesso à câmara, galeria ou área de transferência.")
        }
        .fullScreenCover(item: $sample) { source in
            XauXatAvatarEditor(image: source.image, onCancel: { sample = nil }) { result in
                draft.avatar = result
                sample = nil
            }
        }
    }

    private enum Sample: Int, Identifiable {
        case camera, library, paste
        var id: Int { rawValue }

        var image: UIImage {
            let frame = CGRect(x: 0, y: 0, width: 440, height: 330)
            let colors: [UIColor] = [.systemIndigo, .systemTeal, .systemOrange]
            let symbols = ["mountain.2.fill", "leaf.fill", "moon.stars.fill"]
            return UIGraphicsImageRenderer(size: frame.size).image { context in
                colors[rawValue].setFill()
                context.fill(frame)
                let mark = UIImage(systemName: symbols[rawValue]) ?? UIImage(systemName: "sun.max.fill")
                mark?.withTintColor(.white, renderingMode: .alwaysOriginal)
                    .draw(in: frame.insetBy(dx: 135, dy: 80))
            }
        }
    }
}
