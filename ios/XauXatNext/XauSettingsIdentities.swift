// XauXat 0.0.1 8d263036, Shared/Views/UserSettings/{UserProfilesView,HiddenProfileView}.swift.
// The password prompt is kept separate from ordinary profile search. See ios/NOTICE.md.
import SwiftUI

@MainActor
struct XauSettingsIdentities: View {
    let protectedOnly: Bool
    init(protectedOnly: Bool = false) { self.protectedOnly = protectedOnly }
    @EnvironmentObject private var profile: XauProfile
    @EnvironmentObject private var directory: XauConversations
    @ObservedObject private var plus = XauXatPlusEntitlements.shared
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scene
    @State private var entries: [XauIdentityPreview] = []
    @State private var search = ""
    @State private var password = ""
    @State private var error: String?
    @State private var sheet: IdentityForm.Purpose?
    @State private var work: Task<Void, Never>?
    @State private var request = UUID()
    private var palette: XauXatPalette { XauXatPalette(scheme) }
    private var trimmedSearch: String { search.trimmingCharacters(in: .whitespaces) }
    private var canCreate: Bool { plus.isAuthorized(for: .multipleIdentities) }
    private var canProtect: Bool { plus.isAuthorized(for: .protectedProfiles) && profile.identityCount > 1 }
    private var active: Bool { scene == .active && profile.slotID != nil && profile.name != nil }
    private var ready: Bool { active && !profile.busy && work == nil && sheet == nil }

    var body: some View {
        Group {
            if protectedOnly {
                list
            } else {
                list.searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Pesquisar")
                    .disableAutocorrection(true)
                    .textInputAutocapitalization(.never)
            }
        }
        .navigationBarHidden(false)
        .navigationTitle(protectedOnly ? "Perfis protegidos" : "Identidades XauXat")
        .sheet(item: $sheet, onDismiss: reset) { purpose in
            if let owner = profile.slotID {
                IdentityForm(purpose: purpose, owner: owner, password: password,
                             profile: profile, directory: directory)
            }
        }
        .onAppear { if !protectedOnly { read() } }
        .onChange(of: scene) { phase in
            // Camera and paste permissions can briefly make the scene inactive.
            if phase == .inactive, case .create? = sheet { return }
            if phase != .active { clear() }
            else if !protectedOnly { read() }
        }
        .onChange(of: profile.slotID) { _ in clear() }
        .onDisappear {
            if case .create? = sheet { return }
            clear()
        }
        .privacySensitive()
    }

    private var list: some View {
        XauXatSettingsList {
            if protectedOnly {
                Section {
                    SecureField("Palavra-passe do perfil", text: $password)
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                        .disabled(work != nil)
                        .onChange(of: password) { _ in entries = []; error = nil }
                        .onSubmit { read() }
                        .accessibilityIdentifier("account.identities.password")
                    Button("Mostrar perfis") { read() }
                        .disabled(!ready || !XauIdentityChoice.validPassword(password))
                } footer: {
                    Text("Só aparecem os perfis protegidos com a palavra-passe introduzida.")
                }
            }
            Section {
                if work != nil { ProgressView() }
                if let error { Text(verbatim: error).foregroundStyle(palette.danger) }
                ForEach(entries.filter { trimmedSearch.isEmpty || $0.name.localizedCaseInsensitiveContains(trimmedSearch) }) { row in
                    identity(row)
                }
                if !protectedOnly && trimmedSearch.isEmpty && canCreate {
                    Button { sheet = .create } label: {
                        Label("Adicionar perfil", systemImage: "plus")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .frame(height: 38)
                            .padding(.leading, 16).padding(.vertical, 8).padding(.trailing, 32)
                            .contentShape(Rectangle())
                            .padding(.leading, -16).padding(.vertical, -8).padding(.trailing, -32)
                    }
                    .disabled(!ready)
                    .accessibilityIdentifier("account.create")
                }
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    if !entries.isEmpty { Text("Toca numa identidade para a ativar.") }
                    if !protectedOnly && !canCreate {
                        Text("Manténs acesso às tuas identidades. Para criar ou proteger outra, precisas do XauXat Plus.")
                    }
                }
                .foregroundColor(palette.muted)
                .font(.system(size: 11))
                .padding(.top, 8)
            }
            if !protectedOnly {
                Section {
                    NavigationLink { XauSettingsIdentities(protectedOnly: true) } label: {
                        Label("Perfis protegidos", systemImage: "lock")
                    }
                    if !canCreate {
                        NavigationLink { XauXatPlusView(plus: plus) } label: {
                            Label("XauXat Plus", systemImage: "plus.circle")
                        }
                    }
                } footer: {
                    if canCreate && profile.identityCount == 1 {
                        Text("Para proteger um perfil, mantém pelo menos outra identidade visível.")
                    }
                }
            }
        }
    }

    private func identity(_ row: XauIdentityPreview) -> some View {
        HStack(spacing: 12) {
            Button { activate(row) } label: {
                HStack {
                    XauAccountImage(photo: row.photo, size: 38)
                        .padding(.trailing, 12)
                    Text(verbatim: row.name).lineLimit(1)
                    Spacer()
                    if row.active {
                        Image(systemName: "checkmark").foregroundColor(palette.ink)
                    } else if row.protected {
                        Image(systemName: "lock").foregroundColor(palette.muted)
                    } else {
                        Image(systemName: "checkmark").foregroundColor(.clear).accessibilityHidden(true)
                    }
                }
                .foregroundColor(palette.ink)
                .contentShape(Rectangle())
            }
            .accessibilityAddTraits(row.active ? .isSelected : [])
            .buttonStyle(.plain)
            if row.protected || canProtect {
                Menu {
                    protectionAction(row)
                } label: {
                    Image(systemName: "ellipsis.circle").frame(width: 44, height: 44)
                }
                .accessibilityLabel("Gerir identidade")
            }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            if row.protected || canProtect {
                protectionAction(row).tint(row.protected ? Color.green : Color.gray)
            }
        }
        .disabled(!ready)
    }

    private func protectionAction(_ row: XauIdentityPreview) -> some View {
        Button {
            sheet = row.protected ? .unprotect(row) : .protect(row)
        } label: {
            Label(row.protected ? "Tornar visível" : "Ocultar",
                  systemImage: row.protected ? "lock.open" : "lock")
        }
    }

    private func read() {
        guard ready, let owner = profile.slotID, !protectedOnly || XauIdentityChoice.validPassword(password) else { return }
        let token = request
        let secret = protectedOnly ? password : nil
        error = nil
        entries = []
        work = Task {
            defer { if token == request { work = nil } }
            do {
                let result = try await profile.identities(owner: owner, password: secret)
                guard token == request, active, !Task.isCancelled, profile.slotID == owner,
                      !protectedOnly || password.utf8.elementsEqual((secret ?? "").utf8) else { return }
                entries = result
            } catch {
                guard token == request, !Task.isCancelled, active else { return }
                self.error = (error as? XauIdentityIssue)?.message ?? "Não foi possível abrir os perfis."
            }
        }
    }

    private func activate(_ row: XauIdentityPreview) {
        guard ready, !row.active, let owner = profile.slotID else { return }
        if profile.pinStatus != .ready { sheet = .activate(row); return }
        let token = request
        let choice: XauIdentityChoice = row.protected ? .open(row.id, password) : .select(row.id)
        error = nil
        work = Task {
            defer { if token == request { work = nil } }
            do {
                try await profile.chooseIdentity(choice, owner: owner, access: directory.access,
                                                 disconnect: directory.lock)
            } catch {
                guard token == request, active, !Task.isCancelled, owner == profile.slotID else { return }
                self.error = (error as? XauIdentityIssue)?.message ?? "Não foi possível abrir a identidade."
            }
        }
    }

    private func reset() {
        password = ""
        entries = []
        error = nil
        if !protectedOnly { read() }
    }

    private func clear() {
        request = UUID()
        work?.cancel()
        work = nil
        password = ""
        search = ""
        error = nil
        entries = []
        sheet = nil
    }
}

@MainActor
private struct IdentityForm: View {
    enum Purpose: Identifiable {
        case create, activate(XauIdentityPreview), protect(XauIdentityPreview), unprotect(XauIdentityPreview)

        var id: String {
            switch self {
            case .create: return "create"
            case let .activate(row): return "activate-\(row.id)"
            case let .protect(row): return "protect-\(row.id)"
            case let .unprotect(row): return "unprotect-\(row.id)"
            }
        }
        var title: LocalizedStringKey {
            switch self {
            case .create: return "Criar perfil"
            case .activate: return "Ativar perfil"
            case .protect: return "Ocultar perfil"
            case .unprotect: return "Tornar visível"
            }
        }
    }

    let purpose: Purpose
    let owner: UUID
    let password: String
    @ObservedObject var profile: XauProfile
    @ObservedObject var directory: XauConversations
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @Environment(\.colorScheme) private var scheme
    @State private var name = ""
    @State private var photo: ProfilePhoto?
    @State private var selectingPhoto = false
    @State private var secret = ""
    @State private var confirmation = ""
    @State private var pin = ""
    @State private var error: String?
    @State private var work: Task<Void, Never>?
    private var palette: XauXatPalette { XauXatPalette(scheme) }
    private var active: Bool { scene == .active && owner == profile.slotID && profile.name != nil }

    private var choice: XauIdentityChoice? {
        switch purpose {
        case .create:
            let value = ProfileName.editing(name)
            return ProfileName.valid(value) ? .create(value) : nil
        case let .protect(row):
            guard XauIdentityChoice.validPassword(secret), secret.utf8.elementsEqual(confirmation.utf8) else { return nil }
            return .protect(row.id, secret)
        case let .unprotect(row): return .unprotect(row.id, password)
        case let .activate(row): return row.protected ? .open(row.id, password) : .select(row.id)
        }
    }

    private var ready: Bool {
        active && !selectingPhoto && work == nil && !profile.busy && !profile.pinStatus.blocked &&
        pin.count == 6 && choice != nil
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                HStack {
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").font(.title2).frame(width: 44, height: 44)
                    }.accessibilityLabel("Cancelar")
                }
                Text(purpose.title).font(.title2.bold())
                fields
                SecureField("PIN da aplicação", text: Binding(get: { pin }, set: { value in
                    pin = String(value.filter { $0.isASCII && $0.isNumber }.prefix(6))
                    error = nil
                }))
                .keyboardType(.numberPad)
                .disabled(profile.pinStatus.blocked)
                .frame(minHeight: 44)
                .accessibilityIdentifier("account.identities.pin")
                if let warning = error ?? profile.pinStatus.message {
                    Text(verbatim: warning).foregroundStyle(palette.danger)
                }
                if work == nil {
                    XauXatPrimaryButton(label: purpose.title, enabled: ready, action: submit)
                } else { ProgressView() }
            }
            .disabled(work != nil)
            .multilineTextAlignment(.center)
            .foregroundStyle(palette.ink)
            .padding(.horizontal, 22)
            .padding(.vertical, 16)
        }
        .background(palette.background.ignoresSafeArea())
        .interactiveDismissDisabled(work != nil)
        .privacySensitive()
        .task(id: profile.busy ? nil : profile.pinStatus.blocked) {
            if active && !profile.busy { await profile.watchPIN() }
        }
        .onChange(of: scene) { phase in
            if phase == .inactive, case .create = purpose, work == nil { pin = ""; return }
            if phase != .active { clear(); dismiss() }
        }
        .onDisappear {
            // A full-screen crop or camera must preserve the draft, never the PIN.
            if case .create = purpose, work == nil { pin = ""; return }
            clear()
        }
    }

    @ViewBuilder private var fields: some View {
        switch purpose {
        case .create:
            XauAvatarPicker(photo: $photo, size: 128) { selectingPhoto = $0 }
            TextField("Nome do perfil", text: $name)
                .disableAutocorrection(true)
                .frame(minHeight: 44)
                .accessibilityIdentifier("account.identities.name")
            Text("A nova identidade começa com as suas próprias conversas, grupos e cofres.")
                .foregroundStyle(palette.muted)
            if photo != nil {
                Text("A fotografia será usada apenas neste perfil e partilhada com os seus novos contactos.")
                    .font(.footnote).foregroundStyle(palette.muted)
            }
        case let .activate(row), let .unprotect(row), let .protect(row):
            XauAccountImage(photo: row.photo, size: 72)
            Text(verbatim: row.name).font(.headline)
            if case .protect = purpose {
                SecureField("Palavra-passe para mostrar", text: $secret).frame(minHeight: 44)
                SecureField("Confirmar palavra-passe", text: $confirmation).frame(minHeight: 44)
                if !confirmation.isEmpty && !secret.utf8.elementsEqual(confirmation.utf8) {
                    Text("As palavras-passe não coincidem.").foregroundStyle(palette.danger)
                }
                Text("Guarda a palavra-passe. Vais precisar dela para abrir este perfil em Perfis protegidos. Não há recuperação.")
                    .foregroundStyle(palette.muted)
                if row.active { Text("Ao ocultar, vais entrar noutra identidade visível.") }
            } else if case .unprotect = purpose {
                Text("O perfil volta à lista de identidades e poderá ser aberto sem a palavra-passe do perfil.")
                    .foregroundStyle(palette.muted)
            }
        }
    }

    private func submit() {
        guard ready, let choice else { return }
        if case let .protect(row) = purpose, row.hasPushIntent,
           !row.active || directory.notifications.busy || directory.notifications.status?.state != .off ||
               directory.notifications.status?.unconfirmed == true {
            error = "Abre esta identidade e confirma que as notificações foram desligadas antes de a ocultares."
            pin = ""
            return
        }
        let credential = pin
        let selected = photo
        pin = ""
        error = nil
        work = Task {
            defer { work = nil }
            do {
                try await profile.chooseIdentity(choice, owner: owner, pin: credential, initialPhoto: selected,
                                                 access: directory.access, disconnect: directory.lock)
                if active && !Task.isCancelled { dismiss() }
            } catch ConversationLock.Issue.denied(_) {
                // The profile owns the shared retry count and countdown.
            } catch {
                guard active, !Task.isCancelled else { return }
                self.error = (error as? XauIdentityIssue)?.message ?? XauIdentityIssue.unavailable.message
            }
        }
    }

    private func clear() {
        work?.cancel()
        work = nil
        name = ""
        photo = nil
        selectingPhoto = false
        secret = ""
        confirmation = ""
        pin = ""
        error = nil
    }
}
