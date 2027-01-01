// UI from eXsoria/XauXat 8d263036, Chat/ChatInfoView.swift (Evgeny, SimpleX Chat 2022). AGPL-3.0, see ios/NOTICE.md.
// Adapted from eXsoria/XauXat 141caa446 (368), ChatView and ChatInfoView.
// See ios/NOTICE.md. Resolve actions against live rows, without caching text.
import SwiftUI

// UI from eXsoria/XauXat 8d263036, Chat/ChatView.swift (SimpleX Chat 2022). AGPL-3.0, see ios/NOTICE.md.
struct XauMessageActions: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let outgoing: Bool
    let unavailable: () -> Void
    let report: (() -> Void)?
    let select: (() -> Void)?
    let reply: (() -> Void)?
    let forward: (() -> Void)?
    let edit: (() -> Void)?
    let information: () -> Void
    let export: ConversationExport?

    let selection: ConversationReactions.Selection?
    let react: ((ConversationReactions.Change) -> Void)?
    let erase: (() -> Void)?

    private var items: [XauMessageMenu.Item] {
        XauMessageMenu.items(react: selection.map { !$0.available.isEmpty } == true && react != nil,
                             reply: reply != nil, export: export != nil,
                             edit: outgoing && edit != nil, forward: forward != nil,
                             report: !outgoing && report != nil, select: select != nil)
    }

    var body: some View {
        ForEach(items, id: \.self) { item in
            switch item {
            case .react:
                if let selection, let react {
                    Self.reactionMenu(selection.available) { emoji in
                        if let change = selection.change(emoji), change.add { react(change) }
                    }
                }
            case .reply:
                Button { withAnimation(reduceMotion ? nil : .default) { reply?() } } label: { Label("Responder", systemImage: "arrowshape.turn.up.left") }
                    .accessibilityIdentifier("message.reply")
            case .share:
                XauExportActions(selection: export, only: .share)
            case .copy:
                XauExportActions(selection: export, only: .copy)
            case .edit:
                Button { withAnimation(reduceMotion ? nil : .default) { edit?() } } label: { Label("Editar", systemImage: "square.and.pencil") }
                    .accessibilityIdentifier("message.edit")
            case .forward:
                Button { forward?() } label: { Label("Reencaminhar", systemImage: "arrowshape.turn.up.forward") }
                    .accessibilityIdentifier("message.forward")
            case .information:
                Button(action: information) { Label("Informação", systemImage: "info.circle") }
            case .erase:
                Button(role: .destructive) { erase?() } label: { Label("Apagar", systemImage: "trash") }
                    .disabled(erase == nil)
                    .accessibilityIdentifier("message.erase")
            case .report:
                Button(role: .destructive) { report?() } label: { Label("Denunciar", systemImage: "flag") }
                    .accessibilityIdentifier("message.report")
            case .separator:
                Divider()
            case .select:
                Button { withAnimation(reduceMotion ? nil : .default) { select?() } } label: { Label("Selecionar", systemImage: "checkmark.circle") }
                    .accessibilityIdentifier("message.select")
            }
        }
    }

    @ViewBuilder static func reactionMenu(_ emoji: [ConversationReactions.Emoji],
                                          add: @escaping (ConversationReactions.Emoji) -> Void) -> some View {
        if #available(iOS 16.4, *) {
            ControlGroup {
                if emoji.count > 4 {
                    ForEach(emoji.prefix(3), id: \.self) { icon in
                        Button(icon.glyph) { add(icon) }
                    }
                    Menu {
                        ForEach(emoji.dropFirst(3), id: \.self) { icon in
                            Button(icon.glyph) { add(icon) }
                        }
                    } label: { Image(systemName: "ellipsis") }
                    .accessibilityLabel("Mais reações")
                } else {
                    ForEach(emoji, id: \.self) { icon in
                        Button(icon.glyph) { add(icon) }
                    }
                }
            }
            .controlGroupStyle(.compactMenu)
        } else {
            Menu {
                ForEach(emoji, id: \.self) { icon in
                    Button(icon.glyph) { add(icon) }
                }
            } label: { Label("Reagir…", systemImage: "face.smiling") }
        }
    }
}

struct XauConversationDetails: View {
    @ObservedObject var chat: PairedConversation
    let bookmark: ConversationBookmark
    let search: () -> Void
    let startCall: () -> Void
    @Binding var alias: ContactAlias.Editor
    let saveAlias: () -> Void
    @Environment(\.scenePhase) private var scene
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    @State private var unavailable = false
    @State private var archiveTarget: ConversationArchive.Entry?
    @State private var confirmation: ContactBlock?
    @State private var removal: DeleteChatPrompt?
    @State private var lockRequest: ConversationLock.Request?
    @FocusState private var aliasFocused: Bool
    @State private var showingCode = false
    @State private var showingPreferences = false
    @State private var showingRetention = false
    @State private var showingReport = false
    private var palette: XauXatPalette { XauXatPalette(scheme) }

    private var live: PairedSnapshot? {
        scene == .active ? chat.messages(in: bookmark) : nil
    }

    var body: some View {
        Group {
            if let snapshot = live {
                // The header always identifies the peer. The local name
                // is editable separately, just below the published name.
                details(name: snapshot.name, image: snapshot.photo?.thumbnail)
                    .privacySensitive()
                    .sheet(isPresented: $showingReport) { XauSupport(origin: .contact) }
                    .interactiveDismissDisabled(alias.saving)
                    .sheet(isPresented: $showingCode) {
                        XauVerifyCode(chat: chat, bookmark: bookmark)
                            .id(ObjectIdentifier(bookmark))
                    }
                    .sheet(isPresented: $showingPreferences) {
                        if let current = chat.verificationView(in: bookmark)?.preferences {
                            XauContactPreferences(chat: chat, bookmark: bookmark, original: current)
                                .id(ObjectIdentifier(bookmark))
                        }
                    }
                    .sheet(isPresented: $showingRetention) {
                        if let current = live?.localRetention {
                            XauContactRetention(chat: chat, bookmark: bookmark, original: current)
                                .id(ObjectIdentifier(bookmark))
                        }
                    }
                    .xauArchiveCover(chat: chat, target: $archiveTarget)
                    .xauLockCover(chat: chat, request: $lockRequest)
                    .modifier(DeleteChatCover(chat: chat, prompt: $removal))
                    .xauUnavailable($unavailable)
            } else {
                palette.background.ignoresSafeArea()
            }
        }
        .onChange(of: aliasFocused) { if !$0, alias.issue == nil { saveAlias() } }
        .onChange(of: live != nil) { if !$0 { discardAlias() } }
        .onChange(of: ObjectIdentifier(bookmark)) { _ in discardAlias() }
    }

    private func details(name: String, image: CGImage?) -> some View {
        XauXatSettingsList {
            header(name, image: image)
                .contentShape(Rectangle())
                .onTapGesture { aliasFocused = false }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            XauContactAliasField(text: localName, focus: $aliasFocused, saving: alias.saving,
                                 issue: alias.issue, submit: saveAlias, discard: discardAlias)
                .id(ObjectIdentifier(bookmark))
                .padding(.bottom, 18)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            GeometryReader { g in
                let width = g.size.width / 3
                HStack(alignment: .center, spacing: 8) {
                    quickAction(width, "Pesquisar", icon: "magnifyingglass") {
                        dismiss()
                        search()
                    }
                    quickAction(width, "Áudio", icon: "phone.fill") {
                        guard live?.phase == .active else { unavailable = true; return }
                        startCall()
                    }
                    .disabled(live?.inviteAccess.canCall != true)
                    quickAction(width, LocalizedStringKey(chat.mute.title), icon: chat.mute.icon + ".fill",
                                action: chat.toggleMute)
                        .disabled(chat.changingMute)
                        .accessibilityIdentifier("people.mute")
                }
            }
            .padding(.trailing)
            .frame(maxWidth: .infinity)
            .frame(height: 60)
            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 8))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            if live?.profilePrivate == true, let identity = chat.incognito {
                Section(header: Text("Anónimo").foregroundColor(.secondary)) {
                    HStack {
                        Text("O teu perfil aleatório")
                        Spacer()
                        Text(verbatim: identity.name).foregroundStyle(.brown)
                    }
                    .privacySensitive()
                }
            }
            settings
            controls
        }
        .accessibilityIdentifier("people.info")
    }

    private func header(_ name: String, image: CGImage?) -> some View {
        VStack(spacing: 8) {
            XauXatAvatar(placement: .details, image: image).padding(.vertical, 12)
            let shieldRaise = (UIFont.preferredFont(forTextStyle: .largeTitle).capHeight -
                               UIFont.preferredFont(forTextStyle: .title2).capHeight) / 2
            let displayName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let nameText = live?.verified == true
                ? Text(Image(systemName: "checkmark.shield")).foregroundColor(palette.muted)
                    .font(.title2).baselineOffset(shieldRaise) + Text(" ") + Text(verbatim: displayName).font(.largeTitle)
                : Text(verbatim: displayName).font(.largeTitle)
            nameText
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .padding(.bottom, 2)
                .accessibilityLabel(Text(verbatim: displayName + (live?.verified == true ? ", contacto verificado" : "")))
            XauContactNumber(number: chat.localNumber)
            if let access = live?.inviteAccess, access != .both {
                Text(verbatim: access.label).font(.footnote).foregroundStyle(palette.muted)
                    .accessibilityIdentifier("people.inviteAccess")
            }
            if let current = live { XauProfileText(details: current.details) }
        }
        .frame(maxWidth: .infinity)
    }

    private var localName: Binding<String> {
        Binding(get: {
            guard let snapshot = live else { return "" }
            return alias.text(in: snapshot, bookmark: bookmark)
        }, set: { value in
            guard let snapshot = live else { return }
            alias.type(value, in: snapshot, bookmark: bookmark)
        })
    }

    private func discardAlias() {
        alias = ContactAlias.Editor()
        aliasFocused = false
    }

    private func quickAction(_ width: CGFloat, _ label: LocalizedStringKey, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon).resizable().scaledToFit().frame(width: 20, height: 20)
                Text(label).font(.caption)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .foregroundColor(.accentColor)
            .background(Color(.secondarySystemGroupedBackground))
            .cornerRadius(10.0)
            .frame(width: width, height: 60)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var settings: some View {
        Section {
            if let snapshot = chat.verificationView(in: bookmark) {
                Button {
                    aliasFocused = false
                    showingCode = true
                } label: {
                    Label(snapshot.verified ? "Ver código de segurança" : "Verificar código de segurança",
                          systemImage: snapshot.verified ? "checkmark.shield" : "shield")
                        .foregroundColor(palette.ink)
                }
                .disabled(alias.saving || chat.busy)
                .accessibilityIdentifier("people.verify")
            }
            Button {
                aliasFocused = false
                if chat.verificationView(in: bookmark)?.preferences != nil { showingPreferences = true }
                else { unavailable = true }
            } label: {
                Label("Preferências de contacto", systemImage: "switch.2").foregroundColor(palette.ink)
            }
            .disabled(alias.saving || chat.busy)
            .accessibilityIdentifier("people.preferences")
            if let value = live?.deliveryReceipts {
                XauDeliveryReceipts(chat: chat, bookmark: bookmark, value: value)
                    .disabled(alias.saving || chat.busy)
            } else {
                Label("Enviar confirmações", systemImage: "checkmark.message").foregroundColor(.secondary)
            }
            XauConversationThemeButton(chat: chat, bookmark: bookmark) { aliasFocused = false }
                .disabled(alias.saving)
        }
        Section {
            Button { lockRequest = chat.lockRequest() } label: {
                Label(chat.isConversationLocked ? "Destrancar conversa" : "Trancar conversa",
                      systemImage: chat.isConversationLocked ? "lock.open" : "lock")
                    .foregroundColor(palette.ink)
            }
            .accessibilityIdentifier("people.lock")
        } footer: {
            Text("As conversas trancadas ocultam as pré-visualizações das mensagens.")
        }
        Section {
            Button { archiveTarget = chat.archiveTarget } label: {
                Label("Arquivar conversa", systemImage: "archivebox")
                    .foregroundColor(palette.ink)
            }
            .accessibilityIdentifier("people.archive")
        } footer: {
            Text("Encontras as conversas arquivadas em Privacidade e segurança → Conversas arquivadas.")
        }
        Section {
            Button { showingRetention = true } label: {
                HStack {
                    Label("Apagar automaticamente", systemImage: "timer")
                        .foregroundColor(palette.ink)
                    Spacer()
                    Text(verbatim: live?.localRetention?.choice.title ?? "—")
                        .foregroundColor(.secondary)
                }
            }
            .accessibilityIdentifier("people.retention")
            .disabled(live?.localRetention == nil || live?.chatDeleted != false || !chat.canEraseMessage)
        } footer: {
            Text("Apagar mensagens da conversa deste dispositivo.")
        }
    }

    @ViewBuilder private var controls: some View {
        XauContactRoute(chat: chat, bookmark: bookmark)
            .id(ObjectIdentifier(bookmark))
            .disabled(alias.saving)
        Section {
            Button(role: .destructive) { showingReport = true } label: {
                Label("Denunciar contacto", systemImage: "flag").foregroundColor(palette.danger)
            }
            .accessibilityIdentifier("contact.report")
            if chat.snapshot?.phase == .blocked {
                Label("Contacto bloqueado", systemImage: "hand.raised.fill")
                    .foregroundColor(palette.muted)
            } else {
                Button(role: .destructive) { confirmation = chat.blockRequest } label: {
                    Label("Bloquear contacto", systemImage: "hand.raised")
                        .foregroundColor(palette.danger)
                }
                .disabled(chat.blockRequest == nil)
                .accessibilityIdentifier("people.block")
                .alert(item: $confirmation) { request in
                    Alert(
                        title: Text("Bloquear contacto?"),
                        message: Text("Esta ligação será encerrada sem avisar o contacto. O histórico fica neste dispositivo. Um novo convite pode criar outra ligação."),
                        primaryButton: .destructive(Text("Bloquear")) {
                            guard scene == .active, chat.messages(in: bookmark)?.phase == .active else { return }
                            Task { @MainActor in
                                guard chat.messages(in: bookmark)?.phase == .active else { return }
                                await chat.blockContact(request)
                                if chat.snapshot?.phase == .blocked || chat.notice != nil { dismiss() }
                            }
                        },
                        secondaryButton: .cancel(Text("Cancelar"))
                    )
                }
            }
            ClearConversationButton(chat: chat, bookmark: bookmark) {
                Label("Limpar conversa", systemImage: "gobackward")
                    .foregroundColor(palette.danger)
            }
            .accessibilityIdentifier("people.clear")
            Button(role: .destructive) { removal = DeleteChatPrompt(chat, contact: true, details: bookmark) } label: {
                Label("Apagar contacto", systemImage: "person.badge.minus").foregroundColor(palette.danger)
            }
            .accessibilityIdentifier("people.deleteContact")
        }
    }

}

// XauXat 370 ChatInfoView.sendReceiptsOption. See ios/NOTICE.md.
@MainActor
private struct XauDeliveryReceipts: View {
    @ObservedObject var chat: PairedConversation
    let bookmark: ConversationBookmark
    let value: ContactReceipts
    @State private var task: Task<Void, Never>?
    @State private var failed = false
    @Environment(\.scenePhase) private var scene

    var body: some View {
        Picker(selection: Binding(get: { value.choice }, set: change)) {
            ForEach(ContactReceipts.Choice.allCases, id: \.self) { choice in
                Text(verbatim: value.title(choice)).tag(choice)
            }
        } label: {
            Label("Enviar confirmações", systemImage: "checkmark.message")
        }
        .pickerStyle(.menu)
        .disabled(task != nil || scene != .active)
        .accessibilityIdentifier("people.deliveryReceipts")
        .accessibilityHint("Confirma a entrega das próximas mensagens. A leitura permanece privada.")
        .alert("Não foi possível guardar a preferência", isPresented: $failed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Verifica a conversa e tenta novamente.")
        }
        .onDisappear { task?.cancel() }
    }

    private func change(_ choice: ContactReceipts.Choice) {
        guard task == nil, choice != value.choice, scene == .active else { return }
        task = Task { @MainActor in
            defer { task = nil }
            do { try await chat.saveReceipts(choice, approved: value, in: bookmark) }
            catch { if !Task.isCancelled { failed = true } }
        }
    }
}

// XauXat 370 ChatInfoView.localAliasTextEdit. See ios/NOTICE.md.
struct XauContactAliasField: View {
    @Binding var text: String
    let focus: FocusState<Bool>.Binding
    let saving: Bool
    let issue: ContactAlias.Issue?
    let submit: () -> Void
    let discard: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 6) {
            TextField("Definir nome do contacto…", text: $text)
                .autocorrectionDisabled()
                .focused(focus)
                .submitLabel(.done)
                .onSubmit {
                    submit()
                    focus.wrappedValue = false
                }
                .multilineTextAlignment(.center)
                .font(.body)
                .foregroundColor(XauXatPalette(scheme).muted)
                .frame(minHeight: 44)
                .disabled(saving)
                .accessibilityLabel("Nome local")
                .accessibilityHint("Visível só neste dispositivo. Apaga o texto para voltar ao nome de perfil.")
                .accessibilityIdentifier("people.alias")
            if saving {
                ProgressView().accessibilityLabel("A guardar o nome do contacto")
            } else if let message = issue?.message {
                Text(verbatim: message)
                    .font(.footnote).foregroundColor(XauXatPalette(scheme).danger)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("people.alias.error")
                Button("Cancelar edição", action: discard).buttonStyle(.borderless)
            }
        }
        .privacySensitive()
    }
}
