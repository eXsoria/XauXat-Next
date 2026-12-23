// Adaptado do XauXat 141caa446 (build 368), apps/ios/Shared/Views/UserSettings/
// UserProfile.swift e UserProfilesView.swift. Ver ios/NOTICE.md e LICENSE.reference.
// Created by Evgeny Poberezkin on 31/01/2022. Copyright © 2022 SimpleX Chat. All rights reserved.
// 2026-12-23 · Editor de fotografia para o perfil desbloqueado e os seus contactos.
import SwiftUI

@MainActor
struct XauSettingsProfile: View {
    let name: String
    @ObservedObject var account: XauProfile
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scene
    @State private var unavailable = false
    @State private var draft: ProfilePhoto?
    @State private var closePrompt = false
    @State private var saveFailed = false
    private var palette: XauXatPalette { XauXatPalette(scheme) }
    private var changed: Bool { draft != account.publication?.photo }

    init(name: String, account: XauProfile) {
        self.name = name
        self.account = account
        _draft = State(initialValue: account.publication?.photo)
    }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 0) {
                    XauAvatarPicker(photo: $draft)
                        .padding(.top, 18)
                        .padding(.bottom, 34)
                    if account.publication == nil {
                        Text("Não foi possível abrir a fotografia guardada. Podes escolher outra para a substituir.")
                            .font(.footnote).foregroundStyle(palette.danger).padding(.bottom, 12)
                    }
                    XauXatSettingsCard(palette: palette) {
                        field(Text(verbatim: name).foregroundColor(palette.ink))
                            .privacySensitive()
                            .accessibilityIdentifier("account.name")
                        divider
                        field(Text("Bio").foregroundColor(palette.muted))
                        divider
                        field(Text("Adicionar descrição").foregroundColor(palette.ink), arrow: true)
                    }
                    Text("O teu perfil fica guardado neste dispositivo. Ao guardares, partilhas o teu nome e a fotografia com os teus contactos atuais e futuros.")
                        .font(.caption2)
                        .foregroundStyle(palette.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 5)
                        .padding(.top, 8)
                    XauXatSettingsCard(palette: palette) {
                        action("Repor") { draft = account.publication?.photo }
                            .accessibilityIdentifier("account.reset")
                        divider
                        action("Guardar") { save(close: false) }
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
                    Button {
                        if changed { closePrompt = true } else { dismiss() }
                    } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Fechar")
                        .confirmationDialog("Guardar alterações?", isPresented: $closePrompt, titleVisibility: .visible) {
                            Button("Guardar") { save(close: true) }
                            Button("Descartar alterações", role: .destructive) { dismiss() }
                            Button("Cancelar", role: .cancel) {}
                        }
                }
            }
        }
        .navigationViewStyle(.stack)
        .tint(palette.ivory)
        .disabled(account.busy)
        .interactiveDismissDisabled(changed || account.busy)
        .alert("Não foi possível guardar a fotografia.", isPresented: $saveFailed) {
            Button("OK", role: .cancel) {}
        }
        .overlay { if scene != .active { palette.background.ignoresSafeArea() } }
        .xauUnavailable($unavailable)
    }

    private func save(close: Bool) {
        guard scene == .active, changed, !account.busy else { return }
        Task {
            if await account.savePhoto(draft) {
                if close { dismiss() }
            } else if account.name != nil {
                saveFailed = true
            }
        }
    }

    private func action(_ label: LocalizedStringKey, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Text(label)
                .foregroundStyle(changed ? palette.ivory : palette.muted)
                .font(.system(size: 14))
                .frame(maxWidth: .infinity, minHeight: 59, alignment: .leading)
                .padding(.horizontal, 16)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!changed)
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
    var photo: ProfilePhoto?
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
                            XauAccountImage(photo: photo, size: 44)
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
