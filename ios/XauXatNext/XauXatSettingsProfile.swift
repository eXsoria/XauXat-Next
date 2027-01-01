// Adaptado do XauXat 141caa446 (build 368), apps/ios/Shared/Views/UserSettings/
// UserProfile.swift e UserProfilesView.swift. Ver ios/NOTICE.md e LICENSE.reference.
// Created by Evgeny Poberezkin on 31/01/2022. Copyright © 2022 SimpleX Chat. All rights reserved.
// 2026-12-23 · Edição e confirmação do nome e da fotografia, como na 370.
import SwiftUI
import UIKit

@MainActor
struct XauSettingsProfile: View {
    // XauXat 0.0.1 8d263036 · UserSettings/UserProfile.swift · AGPLv3.
    @ObservedObject var account: XauProfile
    @ObservedObject var directory: XauConversations
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scene
    @State private var draft: ProfilePhoto?
    @State private var draftName: String
    @State private var draftDetails: ProfileDetails
    @State private var resizeFailed = false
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
    private var details: ProfileDetails { draftDetails.trimmed }
    private var changedName: Bool { !ProfileName.same(name, ProfileName.singleLine(previous)) }
    private var previousSharedName: String? {
        account.needsPreviousName ? ProfileName.editing(previousDraft) : nil
    }
    private var changed: Bool {
        changedName || details != (account.publication?.details ?? ProfileDetails()) ||
            ProfilePublication.canSave(draft, current: account.publication) ||
            (account.needsPreviousName && !previousDraft.isEmpty)
    }
    private var invalid: Bool {
        invalidName || previousSharedName.map { !ProfileName.valid($0) } == true ||
            !details.fits(image: draft?.dataURL)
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
        _draftDetails = State(initialValue: account.publication?.details ?? ProfileDetails())
    }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 0) {
                    XauAvatarPicker(photo: $draft)
                        .padding(.top, 18)
                        .padding(.bottom, 34)
                    if let image = draft, details.validBio, details.validDescription,
                       !details.fits(image: image.dataURL) {
                        photoBudget(image)
                    }
                    if account.publication == nil && draft == nil {
                        Text("Não foi possível abrir a última versão do perfil. Revê o nome e os textos e substitui ou remove a fotografia antes de voltares a partilhar.")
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
                        Text("Alguns contactos têm uma versão diferente do perfil. Revê os dados antes de voltares a guardar.")
                            .font(.footnote).foregroundStyle(palette.danger)
                            .padding(.bottom, 8)
                    }
                    VStack(spacing: 0) {
                        XauProfileNameField(name: $draftName, focus: $naming, invalid: invalidName, palette: palette)
                        if account.needsPreviousName {
                            divider
                            recoveryField
                        }
                        divider
                        XauProfileTextFields(details: $draftDetails, palette: palette)
                    }
                    .font(.system(size: 14))
                    .background(palette.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    Text("O perfil fica guardado neste dispositivo. Os contactos diretos recebem as alterações quando houver ligação. Os contactos incógnitos mantêm o perfil privado.")
                        .font(.caption2)
                        .foregroundStyle(palette.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 5)
                        .padding(.top, 8)
                    VStack(spacing: 0) {
                        action("Repor", enabled: changed) { reset() }
                            .accessibilityIdentifier("account.reset")
                        divider
                        action("Guardar", enabled: canSave) { confirm() }
                            .accessibilityIdentifier("account.save")
                    }
                    .font(.system(size: 14))
                    .background(palette.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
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
                Button(edit.recipients.isEmpty ? "Guardar" : "Guardar e avisar contactos") {
                    save(edit, close: choice.closing)
                }
            }
            if choice.closing {
                Button("Descartar alterações", role: .destructive) { dismiss() }
            }
            Button("Cancelar", role: .cancel) {}
        } message: { choice in
            Text(verbatim: choice.edit?.disclosure ?? "Revê o nome, a fotografia e os textos antes de guardares.")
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
            draftDetails = ProfileDetails()
            previousDraft = ""
            dismiss()
        }
        .overlay { if scene != .active { palette.background.ignoresSafeArea() } }
        .privacySensitive()
    }

    private func reset() {
        draft = account.publication?.photo
        draftName = ProfileName.singleLine(previous)
        draftDetails = account.publication?.details ?? ProfileDetails()
        resizeFailed = false
        previousDraft = ""
        naming = false
    }

    private func confirm(close: Bool = false, removeUnreadable: Bool = false) {
        guard scene == .active, !account.busy else { return }
        naming = false
        let edit = invalid ? nil : account.prepareProfile(name: name, photo: draft,
            recipients: directory.profileRecipients(for: account), removeUnreadable: removeUnreadable,
            previousSharedName: previousSharedName, details: details)
        if edit != nil || close { confirmation = Confirmation(edit: edit, closing: close) }
        else { saveFailed = true }
    }

    private func save(_ edit: ProfileEdit, close: Bool) {
        Task {
            guard scene == .active, account.slotID == edit.account,
                  ProfileName.same(name, edit.name), draft == edit.photo, details == edit.details,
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
            Text("Para concluir a alteração do perfil, indica o nome que partilhavas com os contactos pendentes. A verificação é feita neste dispositivo.")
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
            HStack {
                Text(label)
                    .foregroundStyle(enabled ? palette.ivory : palette.muted.opacity(0.45))
                Spacer()
            }
            .frame(minHeight: 59)
            .padding(.horizontal, 16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    private var divider: some View { XauXatSettingsDivider().padding(.horizontal, 16) }

    private func photoBudget(_ image: ProfilePhoto) -> some View {
        VStack(spacing: 8) {
            Text(resizeFailed
                 ? "Escolhe outra fotografia ou reduz o texto do perfil."
                 : "A fotografia e o texto ultrapassam o limite do convite. Podes reduzir a imagem e revê-la antes de guardar.")
                .font(.footnote).foregroundStyle(palette.muted)
            Button("Ajustar fotografia") {
                guard scene == .active, !account.busy, draft == image else { return }
                if let smaller = ProfilePhoto.encode(UIImage(cgImage: image.thumbnail), budget: details.imageLimit) {
                    draft = smaller
                    resizeFailed = false
                } else { resizeFailed = true }
            }
            .frame(minHeight: 44)
            .accessibilityIdentifier("account.fitPhoto")
        }
        .padding(.bottom, 12)
    }
}
