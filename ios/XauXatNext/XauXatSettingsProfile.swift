// Adaptado do XauXat 141caa446 (build 368), apps/ios/Shared/Views/UserSettings/
// UserProfile.swift e UserProfilesView.swift. Ver ios/NOTICE.md e LICENSE.reference.
// 2026-12-22 · Só o perfil desbloqueado. Não recolher alterações que não podem ser guardadas.
import SwiftUI

struct XauSettingsProfile: View {
    let name: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scene
    @State private var unavailable = false
    @State private var imageMenu = false
    private var palette: XauXatPalette { XauXatPalette(scheme) }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 0) {
                    photo
                        .padding(.top, 18)
                        .padding(.bottom, 34)
                    XauXatSettingsCard(palette: palette) {
                        field(Text(verbatim: name).foregroundColor(palette.ink))
                            .privacySensitive()
                            .accessibilityIdentifier("account.name")
                        divider
                        field(Text("Bio").foregroundColor(palette.muted))
                        divider
                        field(Text("Adicionar descrição").foregroundColor(palette.ink), arrow: true)
                    }
                    Text("O teu perfil fica guardado neste dispositivo. Ao adicionares um contacto, partilhas o teu nome com ele.")
                        .font(.caption2)
                        .foregroundStyle(palette.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 5)
                        .padding(.top, 8)
                    XauXatSettingsCard(palette: palette) {
                        field(Text("Repor").foregroundColor(palette.muted))
                        divider
                        field(Text("Guardar").foregroundColor(palette.muted))
                            .accessibilityIdentifier("account.save")
                    }
                    .padding(.top, 30)
                    Spacer(minLength: 40)
                }
                .padding(.horizontal, 22)
            }
            .background(palette.background.ignoresSafeArea())
            .navigationTitle("O teu perfil atual")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Fechar")
                }
            }
        }
        .navigationViewStyle(.stack)
        .tint(palette.ivory)
        .overlay { if scene != .active { palette.background.ignoresSafeArea() } }
        .xauUnavailable($unavailable)
    }

    private var photo: some View {
        Button { imageMenu = true } label: {
            ZStack {
                Image(systemName: "person.crop.circle.fill")
                    .resizable().scaledToFit().frame(width: 160, height: 160)
                    .foregroundStyle(palette.raised)
                Image(systemName: "camera")
                    .resizable().scaledToFit().frame(width: 48)
                    .foregroundStyle(palette.ivory)
            }
        }
        .accessibilityLabel("Imagem de perfil")
        .confirmationDialog("Imagem de perfil", isPresented: $imageMenu, titleVisibility: .visible) {
            Button("Tirar fotografia") { unavailable = true }
            Button("Escolher da fototeca") { unavailable = true }
            Button("Colar imagem") { unavailable = true }
        }
    }

    private var divider: some View { XauXatSettingsDivider().padding(.horizontal, 16) }

    private func field(_ text: Text, arrow: Bool = false) -> some View {
        Button { unavailable = true } label: {
            HStack {
                text
                Spacer()
                if arrow {
                    Image(systemName: "chevron.right").font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.muted.opacity(0.45))
                }
            }
            .font(.system(size: 14))
            .frame(minHeight: 59)
            .padding(.horizontal, 16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct XauSettingsIdentities: View {
    let name: String
    var protectedOnly = false
    @Environment(\.colorScheme) private var scheme
    @State private var unavailable = false
    @State private var search = ""
    private var palette: XauXatPalette { XauXatPalette(scheme) }

    var body: some View {
        XauXatSettingsList {
            Section {
                if search.isEmpty || name.localizedCaseInsensitiveContains(search) {
                    Button { unavailable = true } label: {
                        HStack(spacing: 14) {
                            Image(systemName: "person.crop.circle.fill")
                                .resizable().scaledToFit().frame(width: 44, height: 44)
                                .foregroundStyle(palette.raised)
                            Text(verbatim: name).foregroundStyle(palette.ink).lineLimit(1)
                            Spacer()
                            Image(systemName: protectedOnly ? "lock.open" : "checkmark.circle.fill")
                                .foregroundStyle(protectedOnly ? palette.muted : palette.success)
                        }
                    }
                    .privacySensitive()
                    .accessibilityAddTraits(protectedOnly ? [] : .isSelected)
                }
                if !protectedOnly && search.isEmpty {
                    Button { unavailable = true } label: {
                        Label("Adicionar perfil", systemImage: "plus")
                            .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
                    }
                    .accessibilityIdentifier("account.create")
                }
            } footer: {
                Text("O perfil ativo identifica-te nas conversas neste dispositivo.")
                    .foregroundStyle(palette.muted).font(.system(size: 11))
            }
        }
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Pesquisar")
        .disableAutocorrection(true)
        .textInputAutocapitalization(.never)
        .onDisappear { search = "" }
        .navigationBarHidden(false)
        .navigationTitle(protectedOnly ? "Perfis protegidos" : "Identidades XauXat")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("Editar") { unavailable = true }
            }
        }
        .xauUnavailable($unavailable)
    }
}
