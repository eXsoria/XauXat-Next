// Adaptado do XauXat 141caa446 (build 368), apps/ios/Shared/Views/UserSettings/
// UserProfile.swift e UserProfilesView.swift. Ver ios/NOTICE.md e LICENSE.reference.
// Created by Evgeny Poberezkin on 31/01/2022. Copyright © 2022 SimpleX Chat. All rights reserved.
// 2026-12-23 · Edição e confirmação do nome e da fotografia, como na 370.
import SwiftUI

@MainActor
struct XauSettingsProfile: View {
    @ObservedObject var account: XauProfile
    @ObservedObject var directory: XauConversations
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scene
    @State private var unavailable = false
    @State private var draft: ProfilePhoto?
    @State private var draftName: String
    @State private var previousDraft = ""
    @FocusState private var naming: Bool
    private struct Confirmation {
        let edit: ProfileEdit?
        let closing: Bool
    }
    @State private var confirmation: Confirmation?
    @State private var saveFailed = false
    private var palette: XauXatPalette { XauXatPalette(scheme) }
    private var previous: String { account.name ?? "" }
    private var name: String { ProfileName.editing(draftName) }
    private var changedName: Bool { !ProfileName.same(name, ProfileName.singleLine(previous)) }
    private var previousSharedName: String? {
        account.needsPreviousName ? ProfileName.editing(previousDraft) : nil
    }
    private var changed: Bool {
        changedName || ProfilePublication.canSave(draft, current: account.publication) ||
            (account.needsPreviousName && !previousDraft.isEmpty)
    }
    private var invalid: Bool {
        invalidName || previousSharedName.map { !ProfileName.valid($0) } == true
    }
    private var invalidName: Bool { !ProfileName.valid(name) || (!ProfileName.valid(previous) && !changedName) }
    private var canSave: Bool {
        (changed || account.profileNeedsAttention) && !invalid && resolved &&
            (account.publication != nil || draft != nil)
    }
    private var resolved: Bool { directory.profileRecipients(for: account) != nil }

    init(name: String, account: XauProfile, directory: XauConversations) {
        self.account = account
        self.directory = directory
        _draft = State(initialValue: account.publication?.photo)
        _draftName = State(initialValue: ProfileName.singleLine(account.name ?? name))
    }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 0) {
                    XauAvatarPicker(photo: $draft)
                        .padding(.top, 18)
                        .padding(.bottom, 34)
                    if account.publication == nil && draft == nil {
                        Text("Não foi possível abrir a última versão do perfil. Confirma o nome e substitui ou remove a fotografia para voltar a partilhar.")
                            .font(.footnote).foregroundStyle(palette.danger)
                        Button("Remover fotografia", role: .destructive) { confirm(removeUnreadable: true) }
                            .padding(.vertical, 12)
                            .accessibilityIdentifier("account.removeUnreadablePhoto")
                            .disabled(invalid || !resolved)
                    }
                    if !resolved {
                        Text("Aguarda pela abertura das conversas. Se alguma estiver indisponível, volta a abri-la antes de guardar o perfil.")
                            .font(.footnote).foregroundStyle(palette.danger)
                            .padding(.bottom, 8)
                    }
                    if !ProfileName.valid(previous) {
                        Text("O nome antigo contém caracteres que já não são aceites. Corrige o nome antes de guardares a fotografia.")
                            .font(.footnote).foregroundStyle(palette.danger)
                            .padding(.bottom, 8)
                    }
                    if account.profileNeedsAttention {
                        Text("Alguns contactos têm uma versão diferente do perfil. Confirma o nome e a fotografia antes de voltares a guardar.")
                            .font(.footnote).foregroundStyle(palette.danger)
                            .padding(.bottom, 8)
                    }
                    XauXatSettingsCard(palette: palette) {
                        XauProfileNameField(name: $draftName, focus: $naming, invalid: invalidName, palette: palette)
                        if account.needsPreviousName {
                            divider
                            recoveryField
                        }
                        divider
                        field(Text("Bio").foregroundColor(palette.muted))
                        divider
                        field(Text("Adicionar descrição").foregroundColor(palette.ink), arrow: true)
                    }
                    Text("O perfil fica guardado neste dispositivo. Os contactos diretos recebem as alterações quando houver ligação. Os contactos incógnitos mantêm o perfil privado.")
                        .font(.caption2)
                        .foregroundStyle(palette.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 5)
                        .padding(.top, 8)
                    XauXatSettingsCard(palette: palette) {
                        action("Repor", enabled: changed) { reset() }
                            .accessibilityIdentifier("account.reset")
                        divider
                        action("Guardar", enabled: canSave) { confirm() }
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
                        if changed { confirm(close: true) } else { dismiss() }
                    } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Fechar")
                }
            }
        }
        .navigationViewStyle(.stack)
        .tint(palette.ivory)
        .disabled(account.busy)
        .interactiveDismissDisabled(changed || account.busy)
        .confirmationDialog("Guardar alterações?", isPresented: Binding(
            get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
            titleVisibility: .visible, presenting: confirmation
        ) { choice in
            if let edit = choice.edit {
                Button("Guardar e avisar contactos") { save(edit, close: choice.closing) }
            }
            if choice.closing {
                Button("Descartar alterações", role: .destructive) { dismiss() }
            }
            Button("Cancelar", role: .cancel) {}
        } message: { choice in
            Text(verbatim: choice.edit?.disclosure ?? "Confirma o nome e a fotografia antes de guardares.")
        }
        .alert("Não foi possível guardar o perfil. Confirma as alterações e tenta novamente.", isPresented: $saveFailed) {
            Button("OK", role: .cancel) {}
        }
        .onChange(of: scene) { if $0 != .active { confirmation = nil } }
        .onChange(of: account.needsPreviousName) { _ in
            previousDraft = ""
            confirmation = nil
        }
        .onChange(of: account.slotID) { _ in
            confirmation = nil
            draft = nil
            draftName = ""
            previousDraft = ""
            dismiss()
        }
        .overlay { if scene != .active { palette.background.ignoresSafeArea() } }
        .xauUnavailable($unavailable)
    }

    private func reset() {
        draft = account.publication?.photo
        draftName = ProfileName.singleLine(previous)
        previousDraft = ""
        naming = false
    }

    private func confirm(close: Bool = false, removeUnreadable: Bool = false) {
        guard scene == .active, !account.busy else { return }
        naming = false
        let edit = invalid ? nil : account.prepareProfile(name: name, photo: draft,
            recipients: directory.profileRecipients(for: account), removeUnreadable: removeUnreadable,
            previousSharedName: previousSharedName)
        if edit != nil || close { confirmation = Confirmation(edit: edit, closing: close) }
        else { saveFailed = true }
    }

    private func save(_ edit: ProfileEdit, close: Bool) {
        Task {
            guard scene == .active, account.slotID == edit.account,
                  ProfileName.same(name, edit.name), draft == edit.photo,
                  ProfileName.same(previousSharedName ?? "", edit.previousSharedName ?? "") else { return }
            let recipients = directory.profileRecipients(for: account)
            if await account.saveProfile(edit, recipients: recipients) {
                reset()
                if close { dismiss() }
            } else if account.slotID == edit.account {
                saveFailed = true
            }
        }
    }

    private var recoveryField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Para concluir a alteração da fotografia, indica o nome que partilhavas com os contactos pendentes. A verificação é feita neste dispositivo.")
                .font(.footnote).foregroundStyle(palette.muted)
            TextField("Nome anteriormente partilhado", text: $previousDraft)
                .disableAutocorrection(true)
                .submitLabel(.done)
                .privacySensitive()
                .foregroundStyle(palette.ink)
                .frame(minHeight: 44)
                .accessibilityIdentifier("account.previousName")
            if !previousDraft.isEmpty && !ProfileName.valid(ProfileName.editing(previousDraft)) {
                Text("Verifica se o nome anterior está completo e numa só linha.")
                    .font(.footnote).foregroundStyle(palette.danger)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func action(_ label: LocalizedStringKey, enabled: Bool, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Text(label)
                .foregroundStyle(enabled ? palette.ivory : palette.muted)
                .font(.system(size: 14))
                .frame(maxWidth: .infinity, minHeight: 59, alignment: .leading)
                .padding(.horizontal, 16)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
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
