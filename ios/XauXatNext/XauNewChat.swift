// Adaptado de NewChatView.swift, eXsoria/XauXat 141caa446 (368).
// 2026-12-22 · Convites reais do Next. Ver ios/NOTICE.md.
// 2026-12-23 · Cancelamento local e confirmação de remoção pelo servidor.
// Interface de eXsoria/XauXat 8d263036, XauXatHomeView.swift (AGPL-3.0-only).
import SwiftUI

struct XauConnectionStatus: View {
    @ObservedObject var chat: PairedConversation
    @State private var replacing = false

    var body: some View {
        VStack(spacing: 12) {
            switch chat.stage {
            case .unavailable, .uncertain, .missing:
                Text(chat.stage == .missing ? "O histórico desta conversa não está neste dispositivo." :
                     "Não foi possível abrir a conversa.")
                Button("Tentar novamente") { Task { await chat.reopen() } }
                if chat.stage == .missing {
                    Button("Iniciar outra conversa", role: .destructive) { replacing = true }
                        .alert("Substituir a conversa em falta?", isPresented: $replacing) {
                            Button("Substituir", role: .destructive) {
                                Task { await chat.reopen(replacingMissing: true) }
                            }
                            Button("Cancelar", role: .cancel) {}
                        } message: { Text("Não poderás voltar a abrir a conversa anterior.") }
                }
            case .permission:
                Text("A ligação aos servidores está indisponível nesta versão.")
            case .opening, .locked:
                ProgressView()
            case .ready:
                if chat.busy {
                    ProgressView()
                } else if chat.waitingForTor {
                    Text("A ligar ao Tor…")
                    Button("Voltar a ligar") { chat.startTor() }
                } else if let notice = chat.notice {
                    Text(verbatim: notice)
                } else if chat.invitationCheck.inProgress {
                    ProgressView("A restabelecer a ligação…")
                } else if chat.receivingIssue || chat.sendingIssue {
                    Text("A restabelecer a ligação…")
                }
            }
        }
        .font(.footnote).multilineTextAlignment(.center)
    }
}

struct XauNewChat: View {
    let name: String
    let finishGroup: () -> Void
    @EnvironmentObject private var profile: XauProfile
    @ObservedObject var directory: XauConversations
    @ObservedObject var chat: PairedConversation
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scene
    @State private var destination: Destination?

    private enum Destination: Int, Identifiable {
        case conversation
        case privateLink
        case qrCode

        var id: Int { rawValue }
    }

    private enum Section: Hashable { case menu, connect, scan, create }
    @State private var section: Section
    @State private var unavailable = false
    @State private var help = false
    @State private var candidate: XauLegacyInvite.Invitation?
    @State private var locked: XauInviteGuard?
    @State private var creatingCode: (session: ConversationBookmark, draft: XauInviteGuard.Draft)?
    @State private var inbound: String?
    @State private var copyFailed = false
    @State private var issue: String?
    @State private var confirmation: InvitationCancellation?
    @State private var resumed: Bool
    private var palette: XauXatPalette { XauXatPalette(scheme) }
    private var available: Bool {
        !chat.isArchived && !chat.isConversationLocked && !directory.restoring &&
            chat.stage == .ready && chat.connected && !chat.busy && !chat.incognitoIssue
    }

    init(name: String, chat: PairedConversation, directory: XauConversations, scan: Bool,
         invitation: String? = nil, creating: Bool = false, connecting: Bool = false,
         finishGroup: @escaping () -> Void) {
        self.finishGroup = finishGroup
        self.name = name
        self.chat = chat
        self.directory = directory
        _section = State(initialValue: creating ? .create : scan ? .scan : connecting ? .connect : .menu)
        _inbound = State(initialValue: invitation)
        _resumed = State(initialValue: chat.snapshot != nil)
    }

    var body: some View {
        NavigationView {
            Group {
                if chat.isArchived || chat.isConversationLocked {
                    palette.background.ignoresSafeArea().onAppear { dismiss() }
                } else if chat.stage == .unavailable || chat.stage == .uncertain || chat.stage == .missing {
                    XauConnectionStatus(chat: chat).padding()
                } else if chat.snapshot == nil && candidate == nil && issue == nil && locked == nil {
                    if section == .menu {
                        menu
                    } else {
                        invitation
                    }
                } else {
                    ScrollView {
                        VStack(spacing: 24) {
                            if let thread = chat.snapshot {
                                if resumed && (thread.phase == .inviting || thread.phase == .joining) {
                                    pendingHeading(thread)
                                }
                                XauContactNumber(number: chat.localNumber)
                                pending(thread)
                            } else if let issue {
                                Text(verbatim: issue)
                                retry
                            } else if let challenge = locked {
                                XauUnlockInvite(request: challenge) { value in
                                    guard scene == .active, locked?.id == challenge.id, challenge.owner == profile.slotID,
                                          !directory.restoring, chat.snapshot == nil else { return }
                                    locked = nil
                                    if directory.owns(value.link) {
                                        issue = "Este convite é teu. Lê o código de outra pessoa."
                                    } else {
                                        candidate = value
                                    }
                                } cancel: {
                                    guard locked?.id == challenge.id else { return }
                                    locked = nil
                                    section = .scan
                                }
                                .id(challenge.id)
                            } else if let candidate {
                                let pairing = chat.pairingProfile(named: name)
                                XauContactNumber(number: chat.localNumber)
                                Text(candidate.isAddress ? "Pedir ligação" : "Adicionar contacto").font(.title2.bold())
                                if candidate.access != .both {
                                    Text(verbatim: candidate.access.label).font(.headline)
                                }
                                if candidate.isAddress {
                                    Text("Este é um endereço de contacto. A pessoa recebe o teu pedido e decide se quer aceitar.")
                                        .multilineTextAlignment(.center).foregroundStyle(palette.muted)
                                }
                                if let seconds = candidate.expiresAt {
                                    expiryLabel(Date(timeIntervalSince1970: Double(seconds)))
                                }
                                contactPrivacy
                                if chat.incognito == nil {
                                    XauProfileSharing(approved: pairing, accepting: false)
                                }
                                XauXatPrimaryButton(label: candidate.isAddress ? "Enviar pedido de ligação" : "Adicionar contacto",
                                                    enabled: available && ProfileName.valid(name)) {
                                    Task { @MainActor in
                                        guard scene == .active, available, chat.snapshot == nil,
                                              self.candidate == candidate else { return }
                                        if let end = candidate.expiresAt, Double(end) <= Date().timeIntervalSince1970 {
                                            self.candidate = nil
                                            issue = "O convite expirou."
                                            return
                                        }
                                        guard !directory.owns(candidate.link) else {
                                            self.candidate = nil
                                            issue = "Este convite é teu. Lê o código de outra pessoa."
                                            return
                                        }
                                        chat.name = name
                                        chat.invitation = candidate.link
                                        await chat.join(approved: pairing, expiresAt: candidate.expiresAt, permissions: candidate.access)
                                    }
                                }
                                .accessibilityIdentifier("contact.confirm")
                                retry
                            }
                            if chat.snapshot?.phase != .active { XauConnectionStatus(chat: chat) }
                        }
                        .padding(.horizontal, 22).padding(.top, 48)
                    }
                }
            }
            .alert(item: $confirmation) { request in
                let localOnly = request.choice == .forget
                let forgetMessage = chat.snapshot?.contactDeleted == true
                    ? "O contacto já foi apagado. O servidor ainda não confirmou a remoção da fila. Se desistires, não poderás voltar a tentar."
                    : "O servidor ainda não confirmou a remoção. Se removeres o convite deste dispositivo, não poderás voltar a tentar."
                let address = chat.snapshot?.contactRequest == true
                return Alert(
                    title: Text(localOnly ? "Remover só neste dispositivo?" : address ? "Cancelar pedido?" : "Cancelar este convite?"),
                    message: Text(localOnly
                        ? forgetMessage
                        : address ? "Deixarás de receber a resposta. O perfil que já enviaste pode continuar visível para a outra pessoa."
                        : "O convite deixará de funcionar neste dispositivo. Se houver ligação ao Tor, vamos também pedir a remoção da tua fila no servidor."),
                    primaryButton: .destructive(Text(localOnly ? "Remover" : address ? "Cancelar pedido" : "Cancelar convite")) { submit(request) },
                    secondaryButton: .cancel(Text("Voltar"))
                )
            }
            .background(palette.background.ignoresSafeArea())
            .navigationTitle(chat.snapshot?.contactDeleted == true ? "Apagar contacto" :
                                (section == .scan && candidate == nil && chat.snapshot == nil ? "Ler código QR" : "Nova conversa"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    if section != .menu || chat.snapshot?.phase == .inviting {
                        Button { help = true } label: { Image(systemName: "info.circle") }
                            .tint(Color(red: 222 / 255, green: 206 / 255, blue: 175 / 255))
                            .accessibilityLabel("Sobre os convites")
                            .accessibilityIdentifier("invite.info")
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .foregroundStyle(section == .menu ? palette.ink : scheme == .dark
                                             ? Color(red: 222 / 255, green: 206 / 255, blue: 175 / 255)
                                             : Color(red: 23 / 255, green: 19 / 255, blue: 14 / 255))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Fechar")
                }
            }
        }
        .navigationViewStyle(.stack)
        .tint(palette.ink)
        .interactiveDismissDisabled(chat.busy)
        .onAppear {
            guard let raw = inbound, chat.snapshot == nil else { return }
            inbound = nil
            candidate = checked(raw)
        }
        .fullScreenCover(item: $destination, onDismiss: {
            // With a real pending connection, the next entry point is its
            // row in Chats. Do not prepare or reserve another contact slot.
            if chat.snapshot != nil { dismiss() }
        }) { destination in
            XauNewChat(name: name, chat: chat, directory: directory,
                       scan: destination == .qrCode, creating: destination == .privateLink,
                       connecting: destination == .conversation, finishGroup: finishGroup)
                .environmentObject(profile)
        }
        .sheet(isPresented: $help) { XauInviteHelp() }
        .xauUnavailable($unavailable)
        .overlay { if scene != .active { palette.background.ignoresSafeArea() } }
        .onChange(of: chat.snapshot?.phase) { phase in
            if phase == nil || phase == .active { confirmation = nil }
            if phase != .inviting { creatingCode = nil }
            if phase == .active && destination == nil { dismiss() }
            if phase != nil { candidate = nil; locked = nil; section = .menu }
        }
        .onChange(of: profile.slotID) { _ in
            creatingCode = nil
            locked = nil
            candidate = nil
            dismiss()
        }
        .onChange(of: scene) { if $0 != .active { confirmation = nil; creatingCode = nil } }
        .onDisappear {
            creatingCode = nil
            confirmation = nil
            locked = nil
            candidate = nil
            chat.invitation = ""
            chat.name = ""
        }
    }

    private func submit(_ request: InvitationCancellation) {
        Task { @MainActor in
            guard scene == .active, !directory.restoring else { return }
            if await chat.cancelInvitation(request) { dismiss() }
        }
    }

    private var retry: some View {
        Button("Ler outro código QR") {
            candidate = nil
            issue = nil
            chat.invitation = ""
            section = .scan
        }.disabled(chat.busy)
    }

    private var menu: some View {
        ViewThatFits(in: .vertical) {
            menuContent
            ScrollView { menuContent }
        }
    }

    private var menuContent: some View {
        VStack(spacing: 0) {
            XauXatSettingsCard(palette: palette) {
                Button {
                    destination = .conversation
                } label: {
                    XauXatSettingsRow(
                        palette: palette,
                        symbol: "bubble.left",
                        title: "Nova conversa",
                        value: String(localized: "Conversa privada")
                    )
                }
                .accessibilityIdentifier("people.conversation")

                NavigationLink {
                    XauCreateGroup(groups: directory.groups, directory: directory, profile: profile, finish: finishGroup)
                        .navigationTitle("Criar grupo")
                        .navigationBarTitleDisplayMode(.inline)
                } label: {
                    XauXatSettingsRow(
                        palette: palette,
                        symbol: "person.3",
                        title: "Criar grupo",
                        value: String(localized: "Convidar membros")
                    )
                }
                .accessibilityIdentifier("xauxat.newGroup")

                Button {
                    destination = .privateLink
                } label: {
                    XauXatSettingsRow(
                        palette: palette,
                        symbol: "qrcode",
                        title: "Criar código QR privado",
                        value: String(localized: "Partilhar para estabelecer ligação")
                    )
                }
                .accessibilityIdentifier("people.privateQR")

                Button {
                    destination = .qrCode
                } label: {
                    XauXatSettingsRow(
                        palette: palette,
                        symbol: "qrcode.viewfinder",
                        title: "Ler código QR",
                        value: String(localized: "Ligar de imediato"),
                        showSeparator: false
                    )
                }
                .accessibilityIdentifier("contact.scan")
            }
            .buttonStyle(.plain)

            Spacer()
        }
        .padding(.top, 88)
        .padding(.horizontal, 22)
        .background(palette.background.ignoresSafeArea())
    }

    // NewChatView.swift · eXsoria/XauXat 8d263036, AGPL-3.0-only.
    private var xauXatPageBackground: Color {
        scheme == .dark
            ? Color(red: 29 / 255, green: 29 / 255, blue: 30 / 255)
            : Color(red: 244 / 255, green: 240 / 255, blue: 232 / 255)
    }

    private var invitation: some View {
        VStack(alignment: .leading) {
            Picker("Nova conversa", selection: Binding(
                get: { section == .connect ? Section.scan : section },
                set: { section = $0 }
            )) {
                Label("Criar código QR", systemImage: "qrcode").tag(Section.create)
                Label("Ler código QR", systemImage: "qrcode.viewfinder").tag(Section.scan)
            }
            .pickerStyle(.segmented)
            .disabled(chat.busy)
            .padding()
            VStack {
                if section == .create {
                    ScrollView {
                        contactPrivacy.padding(.horizontal, 22)
                        XauInviteOptions(available: available) { expiresAt, draft, permissions in
                            Task { @MainActor in
                                guard scene == .active, section == .create, available, chat.snapshot == nil else { return }
                                if let draft, draft.owner != profile.slotID { return }
                                creatingCode = draft.map { (session: chat.bookmark, draft: $0) }
                                await chat.invite(expiresAt: expiresAt, requiringCode: draft != nil, permissions: permissions)
                                if chat.snapshot?.protectedLink == nil { creatingCode = nil }
                            }
                        }
                        XauConnectionStatus(chat: chat).padding()
                    }
                    .transition(.move(edge: .leading))
                }
                if section != .create {
                    XauInviteReader(startsCamera: section == .scan, suspended: help || section == .create) { raw in
                        guard section != .create, scene == .active else { return }
                        candidate = checked(raw)
                    }
                    .transition(.move(edge: .trailing))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(xauXatPageBackground)
            .animation(.easeInOut(duration: 0.3333), value: section)
            .gesture(DragGesture(minimumDistance: 20.0, coordinateSpace: .local)
                .onChanged { value in
                    guard !help, !chat.busy, scene == .active else { return }
                    switch(value.translation.width, value.translation.height) {
                    case (...0, -30...30): // left swipe
                        if section == .create {
                            section = .scan
                        }
                    case (0..., -30...30): // right swipe
                        if section != .create {
                            section = .create
                        }
                    default: break
                    }
                },
                including: .all
            )
        }
        .background(xauXatPageBackground.ignoresSafeArea())
        .tint(Color(red: 222 / 255, green: 206 / 255, blue: 175 / 255))
    }

    private var contactPrivacy: some View { XauContactPrivacy(chat: chat, palette: palette) }

    // ContactConnectionInfo, eXsoria/XauXat 8d263036.
    private func pendingHeading(_ thread: PairedSnapshot) -> some View {
        VStack(alignment: .leading) {
            Text(thread.phase == .inviting ? "Convidaste um contacto" :
                    thread.contactRequest ? "Pediste uma ligação" : "Aceitaste uma ligação")
                .font(.largeTitle)
                .bold()
                .padding(.bottom)
            if thread.phase == .inviting {
                Text(thread.inviteExpired ? "O convite expirou." : "A aguardar que o contacto aceite o teu convite.")
            } else {
                Text(verbatim: thread.joiningTitle)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func pending(_ thread: PairedSnapshot) -> some View {
        if thread.phase == .inviting {
            XauXatSettingsCard(palette: palette) {
                VStack(spacing: 12) {
                    LabeledContent("Estado do convite", value: thread.inviteExpired ? "Expirado" : "Ativo")
                    if let end = thread.inviteExpiresAt {
                        LabeledContent("Expira", value: end.formatted(date: .abbreviated, time: .shortened))
                            .accessibilityIdentifier("invite.deadline")
                    }
                    LabeledContent("Mensagens", value: thread.inviteAccess.canMessage ? "Sim" : "Não")
                    LabeledContent("Chamadas de áudio", value: thread.inviteAccess.canCall ? "Sim" : "Não")
                }
                .padding(16)
            }
        } else {
            if let end = thread.inviteExpiresAt { expiryLabel(end) }
            if thread.inviteAccess != .both && thread.phase != .invalidated {
                Text(verbatim: thread.inviteAccess.label).font(.headline)
            }
        }
        switch thread.phase {
        case .inviting:
            if thread.protectedLink != nil || thread.signedLink != nil {
                if scene == .active, !chat.busy, let request = chat.outboundInvitation(),
                   request.owner == profile.slotID {
                    let code = creatingCode?.session === chat.bookmark && creatingCode?.draft.owner == request.owner
                        ? creatingCode?.draft.code : nil
                    XauIssuedInvite(request: request, chat: chat, code: code)
                        .id(ObjectIdentifier(chat.bookmark))
                }
            } else if !chat.busy {
                shareCode(thread.link, until: thread.inviteExpiresAt)
            }
            contactPrivacy
        case .joining:
            if !resumed { Text(verbatim: thread.joiningTitle) }
            if thread.contactRequest && thread.confirmationPending == false {
                Text("Podes fechar este ecrã. Quando a pessoa aceitar, confirma a ligação na lista de conversas.")
                    .font(.footnote).foregroundStyle(palette.muted).multilineTextAlignment(.center)
            }
        case .consent:
            if thread.contactRequest {
                addressReply(thread)
            } else {
                let pairing = chat.pairingProfile(named: name)
                Text(verbatim: thread.name).font(.title2.bold())
                XauProfileText(details: thread.details)
                contactPrivacy
                if chat.incognito == nil {
                    XauProfileSharing(approved: pairing, accepting: true)
                }
                XauXatPrimaryButton(label: "Aceitar contacto", enabled: available && ProfileName.valid(name)) {
                    Task {
                        guard scene == .active, available else { return }
                        chat.name = name
                        await chat.confirm(approved: pairing)
                    }
                }
            }
        case .invalidated:
            if let pending = thread.revocationPending {
                Text(thread.inviteExpired ? "Convite expirado" : thread.contactDeleted ? "Contacto apagado" : "Convite cancelado")
                    .font(.title2.bold())
                if pending && !chat.busy {
                    Text(thread.inviteExpired
                         ? "Este convite deixou de funcionar. Podes pedir a remoção da fila no servidor."
                         : thread.contactDeleted
                         ? "O contacto e o histórico foram apagados deste dispositivo. Falta confirmar a remoção da fila no servidor."
                         : "O convite foi cancelado neste dispositivo. Falta a confirmação do servidor.")
                        .font(.footnote).foregroundStyle(palette.muted).multilineTextAlignment(.center)
                    XauXatPrimaryButton(label: thread.inviteExpired ? "Remover do servidor" : "Tentar novamente", enabled: available) {
                        guard available, let request = chat.cancellation(.retry) else { return }
                        submit(request)
                    }
                    .accessibilityIdentifier("invite.revoke")
                    Button("Remover deste dispositivo", role: .destructive) {
                        confirmation = chat.cancellation(.forget)
                    }
                    .accessibilityIdentifier("invite.forget")
                }
            } else {
                Text("Este convite já não é válido.")
            }
        case .active:
            Text("Contacto adicionado.")
        case .blocked:
            Text("Contacto bloqueado")
        }
        if thread.awaitingPeer && chat.connected {
            XauXatPrimaryButton(label: "Voltar a ligar", enabled: available && !chat.invitationCheck.inProgress) {
                guard scene == .active, available else { return }
                chat.checkInvitation()
            }
            .accessibilityIdentifier("invite.reconnect")
            .accessibilityHint("Mantém o mesmo convite e volta a verificar se chegou uma resposta.")
        }
        if resumed && (thread.phase == .inviting || thread.phase == .joining) {
            Button { help = true } label: {
                Label("Saber mais sobre os convites", systemImage: "info.circle")
            }
        }
        if let request = chat.cancellation(.cancel) {
            Button(role: .destructive) {
                confirmation = request
            } label: {
                Label(thread.contactRequest ? "Cancelar pedido" : "Cancelar convite", systemImage: "trash")
                    .foregroundColor(.red)
            }
            .accessibilityIdentifier("invite.cancel")
        }
    }

    private func addressReply(_ reply: PairedSnapshot) -> some View {
        let session = chat.bookmark
        let owner = profile.slotID
        return VStack(spacing: 18) {
            XauXatAvatar(placement: .details, image: reply.photo?.thumbnail)
            Text(verbatim: reply.name).font(.title2.bold())
            XauProfileText(details: reply.details)
            Text(reply.profilePrivate
                 ? "Esta pessoa aceitou o teu pedido. A ligação vai usar o perfil privado que enviaste."
                 : "Esta pessoa aceitou o teu pedido. Confirma para iniciar a conversa com o perfil que enviaste.")
                .foregroundStyle(palette.muted).multilineTextAlignment(.center)
            XauXatPrimaryButton(label: "Confirmar ligação", enabled: available && owner != nil) {
                Task { @MainActor in
                    guard let owner, scene == .active, available, owner == profile.slotID else { return }
                    await chat.acceptAddressReply(reply, for: owner, session: session)
                }
            }
            .accessibilityIdentifier("contact.confirmAddress")
        }
        .privacySensitive()
    }

    private func expiryLabel(_ end: Date) -> some View {
        Label("Expira a \(end.formatted(date: .abbreviated, time: .shortened))", systemImage: "clock")
            .font(.footnote).foregroundStyle(palette.muted)
            .accessibilityIdentifier("invite.deadline")
    }

    @ViewBuilder private func shareCode(_ link: String, until end: Date?) -> some View {
        // The issuer enforces the deadline even when reading this QR.
        XauInvitationImage(link: link, palette: palette)
        Button("Copiar link") {
            guard scene == .active, chat.snapshot?.phase == .inviting,
                  chat.snapshot?.link == link, chat.snapshot?.inviteExpiresAt == end else { return }
            let now = Date()
            let limit = now.addingTimeInterval(300)
            let share: String
            do {
                if let end {
                    share = try XauLegacyInvite.signedLink(link, expiresAt: Int64(end.timeIntervalSince1970), now: now)
                } else {
                    share = link
                }
                UIPasteboard.general.setItems([["public.utf8-plain-text": share]],
                    options: [.localOnly: true, .expirationDate: min(limit, end ?? limit)])
            } catch {
                copyFailed = true
            }
        }
        .alert("Não foi possível copiar este convite.", isPresented: $copyFailed) {
            Button("OK", role: .cancel) {}
        }
    }

    private func checked(_ raw: String) -> XauLegacyInvite.Invitation? {
        do {
            if raw.hasPrefix(XauInviteGuard.prefix) {
                guard let owner = profile.slotID else { throw XauInviteGuard.Failure.unavailable }
                locked = try XauInviteGuard(raw, owner: owner)
                return nil
            }
            let invitation = try XauLegacyInvite.read(raw)
            guard !directory.owns(invitation.link) else {
                issue = "Este convite é teu. Lê o código de outra pessoa."
                return nil
            }
            return invitation
        }
        catch XauLegacyInvite.Failure.expired { issue = "O convite expirou." }
        catch XauLegacyInvite.Failure.unsupported { issue = "Pede um convite privado de utilização única." }
        catch { issue = "Este código QR não é um convite válido." }
        return nil
    }
}

struct XauContactPrivacy: View {
    @ObservedObject var chat: PairedConversation
    let palette: XauXatPalette

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Toggle("Incógnito", isOn: Binding(
                get: { chat.incognito != nil },
                set: { choice in Task { await chat.useIncognito(choice) } }
            ))
            .accessibilityIdentifier("invite.incognito")
            .tint(palette.selectedTab)
            if let identity = chat.incognito {
                Text(verbatim: ContactIncognito.disclosure(name: identity.name))
                    .font(.footnote).foregroundStyle(palette.muted)
                Button("Gerar outro nome") { Task { await chat.useIncognito(true) } }
                    .font(.subheadline)
            }
            if chat.incognitoIssue {
                Text("Não foi possível guardar a escolha. Volta a escolher o perfil antes de continuar.")
                    .font(.footnote).foregroundStyle(palette.danger)
            }
        }
        .disabled(chat.stage != .ready || chat.busy)
        .privacySensitive()
    }
}
