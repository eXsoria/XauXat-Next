// Ported from eXsoria/XauXat 8d263036, apps/ios/Shared/Views/Chat/{ChatView,ChatInfoToolbar}.swift.
// Copyright © 2022 SimpleX Chat, Evgeny Poberezkin and XauXat contributors. AGPL-3.0.
// The displayed snapshot, bookmarks, protected content and actions still belong to Next.
// Referência visual: eXsoria/XauXat 141caa446 (build 368), ChatView,
// ChatInfoToolbar, ComposeMessage e ThemeTypes. Sem código do motor anterior.

import SwiftUI

struct XauXatConversationView: View {
    @ObservedObject var chat: PairedConversation
    @EnvironmentObject private var directory: XauConversations
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scene
    @Environment(\.dismiss) private var dismiss
    @State private var route = UUID()
    @StateObject private var appearance = XauChatAppearance()
    @State private var alias = ContactAlias.Editor()
    @FocusState private var composing: Bool
    @FocusState private var finding: Bool
    @State private var searching = false
    @State private var details = false
    @State private var showingRetention = false
    @State private var callWarning = false
    @State private var messageInfo: MessageSelection?
    @State private var forwarding: ForwardSelection?
    @State private var selection: ConversationSelection?
    @State private var removingSelection = false
    @State private var sharing: MessageShare?
    @State private var deletion: PendingErasure?
    @State private var timedPrompt: ConversationTimed.Selection?
    @State private var livePrompt: ConversationLive.Offer?
    @State private var loadingPreview: XauWebPreview.Selection?
    @State private var approvedPreview: (selection: XauWebPreview.Selection, card: XauWebPreview)?
    @AppStorage("XauXatNext.live.warned") private var liveWarningSeen = false
    @State private var customTime: ConversationTimed.Selection?
    @State private var attaching = false
    @State private var fileSheet: XauAttachmentSelection?
    @State private var codeText: XauDirectCodeText?
    @State private var unavailable = false
    @State private var showingReport = false
    @State private var presented = false
    @State private var query = ""
    @State private var contentFilter: XauDirectContentFilter?

    private var palette: XauXatPalette { XauXatPalette(scheme) }
    private var champagne: Color {
        scheme == .dark ? palette.ivory : Color(red: 146 / 255, green: 113 / 255, blue: 65 / 255)
    }

    // The parent owns the profile, PIN and reactivation after a system prompt.
    // Never keep a copy of the contact or its messages after the engine locks.
    private var live: PairedSnapshot? {
        guard scene == .active else { return nil }
        return chat.messages(for: route)
    }

    private var reading: Bool {
        presented && selection == nil && !searching && !details && !showingRetention && !showingReport && directory.calls.current == nil &&
        messageInfo == nil && forwarding == nil && sharing == nil &&
        deletion == nil && !unavailable && !attaching && fileSheet == nil && codeText == nil &&
        timedPrompt == nil && customTime == nil && loadingPreview == nil && live != nil
    }

    var body: some View {
        // Keep a single navigation lifetime when the PIN challenge is
        // replaced by the authorised history. Group forwards onDisappear
        // to each conditional branch, which would revoke the fresh grant.
        ZStack {
            if let snapshot = live {
                let style = appearance.current(chat, in: chat.bookmark)?
                    .style(dark: scheme == .dark, inheriting: chat.profileTheme(in: chat.bookmark)) ?? .init()
                VStack(spacing: 0) {
                    if searching { searchBar }
                    aliasWarning
                    if let notice = chat.notice {
                        Text(verbatim: notice)
                            .font(.footnote).padding(10)
                            .frame(maxWidth: .infinity).background(.regularMaterial)
                    }
                    if chat.hasRejectedDraft {
                        HStack {
                            Button("Juntar texto recusado ao rascunho") { chat.resolveRejectedDraft(keep: true) }
                            Spacer()
                            Button("Descartar", role: .destructive) { chat.resolveRejectedDraft(keep: false) }
                        }
                        .font(.footnote).padding(10).background(.regularMaterial)
                    }
                    ConversationHistory(chat: chat, bookmark: chat.bookmark, rows: snapshot.rows,
                                        nameChanges: snapshot.nameChanges, query: query, filter: contentFilter,
                                        composing: composing, reading: reading, dismissKeyboard: dismissKeyboard,
                                        closeSearch: clearSearch, unavailable: notImplemented)
                        .id(ObjectIdentifier(chat.bookmark))
                        .environment(\.messageActions, messageActions(for: chat.bookmark))
                        .modifier(MessageExportHost(chat: chat, sharing: $sharing,
                                                    enabled: !details && messageInfo == nil && forwarding == nil &&
                                                        deletion == nil && fileSheet == nil && codeText == nil && !unavailable))
                    if let selection, selection.session === chat.bookmark {
                        XauSelectionTools(chat: chat, route: route, selection: selection, removing: $removingSelection,
                                          forward: { self.selection = nil; forwarding = $0 },
                                          finish: { self.selection = nil })
                            .onChange(of: snapshot.rows.map(\.rowID)) { ids in
                                if !removingSelection { self.selection?.retain(Set(ids)) }
                            }
                    } else if snapshot.phase == .blocked {
                        blockedFooter(pending: snapshot.revocationPending == true)
                    } else if !snapshot.inviteAccess.canMessage {
                        Label("Este convite só permite chamadas de áudio.", systemImage: "phone.fill")
                            .font(.footnote).foregroundStyle(.secondary).padding()
                            .accessibilityIdentifier("invite.callsOnly")
                    } else {
                        if fileSheet == nil { XauTransferStatus(transfers: chat.transfers) }
                        if let writing = chat.liveWriting, writing.route == route,
                           writing.bookmark === chat.bookmark {
                            XauLiveComposer(chat: chat, session: writing.session, focus: $composing, visible: reading)
                                .id(writing.session)
                        } else {
                            idleComposer
                        }
                    }
                }
                .background(XauChatWallpaper(scheme: scheme, style: style).ignoresSafeArea())
                .environment(\.xauChatStyle, style.bubbleColors)
                .task(id: ObjectIdentifier(chat.bookmark)) { [bookmark = chat.bookmark] in
                    await appearance.read(chat, in: bookmark)
                }
                .onDisappear { appearance.clear() }
                .privacySensitive()
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        if let selection {
                            Text(selection.count == 0 ? "Nada selecionado" : "Selecionadas \(selection.count)")
                                .font(.headline)
                        } else { title(snapshot.contactName, image: snapshot.photo?.thumbnail) }
                    }
                    ToolbarItem(placement: .navigationBarTrailing) {
                        if selection != nil {
                            Button("Cancelar") { withAnimation { selection = nil } }.disabled(removingSelection)
                        } else { options }
                    }
                }
                .sheet(isPresented: $showingReport) { XauSupport(origin: .message) }
                .sheet(isPresented: $details, onDismiss: closeDetails) {
                    XauConversationDetails(chat: chat, bookmark: chat.bookmark, search: startSearch,
                                           startCall: startCall, alias: $alias, saveAlias: saveAlias)
                        .environmentObject(appearance)
                }
                .sheet(isPresented: $showingRetention) {
                    if let current = live?.localRetention {
                        XauContactRetention(chat: chat, bookmark: chat.bookmark, original: current)
                            .id(ObjectIdentifier(chat.bookmark))
                    }
                }
                .alert("Chamada indisponível", isPresented: $callWarning) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text("Usa uma conversa ativa, sem bloqueio, e conclui a operação em curso antes de ligar.")
                }
                .sheet(item: $messageInfo) { selection in
                    XauMessageInfo(chat: chat, selection: selection)
                }
                .sheet(item: $forwarding) { selection in
                    XauForwardText(chat: chat, selection: selection)
                }
                .sheet(item: $fileSheet) { item in
                    XauAttachmentSheet(chat: chat, selection: item)
                }
                .sheet(item: $codeText) { item in
                    XauDirectCodeSheet(chat: chat, request: item) {
                        presented && route == item.ticket && codeText?.id == item.id
                    }
                }
                .confirmationDialog("Eliminar mensagem?", isPresented: deleting, titleVisibility: .visible,
                                    presenting: deletion) { request in
                    Button("Eliminar para mim", role: .destructive) {
                        Task { @MainActor in
                            guard presented, live != nil else { return }
                            await chat.erase(request.selection, in: request.bookmark)
                        }
                    }
                    .accessibilityIdentifier("message.erase.local")
                    if snapshot.phase == .active, request.selection.canMarkForEveryone() {
                        Button(request.fullDelete ? "Eliminar para todos" : "Marcar como eliminada para todos", role: .destructive) {
                            Task { @MainActor in
                                guard presented, live != nil else { return }
                                await chat.retract(request.selection, fullDelete: request.fullDelete, in: request.bookmark)
                            }
                        }
                        .accessibilityIdentifier("message.erase.mark")
                    }
                    Button("Cancelar", role: .cancel) {}
                }
                .xauUnavailable($unavailable)
            } else if presented, scene == .active, let request = chat.lockRequest(opening: route) {
                XauConversationLock(chat: chat, request: request)
                    .id(request.session)
            } else {
                ZStack {
                    palette.background.ignoresSafeArea()
                    if scene == .active {
                        switch chat.stage {
                        case .opening: ProgressView()
                        case .uncertain, .unavailable:
                            VStack(spacing: 16) {
                                Text("Verifica o histórico antes de repetir a operação.")
                                Button("Reabrir conversa") { Task { await chat.reopen() } }
                            }
                            .multilineTextAlignment(.center).padding()
                        default:
                            Image(systemName: "lock.fill").foregroundColor(palette.muted)
                                .accessibilityLabel("Conversa trancada")
                        }
                    }
                }
            }
        }
        .navigationBarHidden(false)
        .onAppear { presented = true }
        .onDisappear {
            presented = false
            selection = nil
            removingSelection = false
            livePrompt = nil
            clearWebPreview()
            alias = ContactAlias.Editor()
            deletion = nil
            forwarding = nil
            fileSheet = nil
            clearTimedPresentation()
            if chat.isConversationLocked { clearPresentation() }
            chat.closeMessages(for: route)
        }
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: scene) { if $0 != .active { clearPresentation() } }
        .onChange(of: chat.stage) { if $0 != .ready { clearPresentation() } }
        .onChange(of: chat.snapshot?.contactDeleted) { deleted in
            if deleted == true {
                clearPresentation()
                dismiss()
            }
        }
        .onChange(of: chat.isArchived) { if $0 { clearPresentation() } }
        .onChange(of: chat.isConversationLocked) { protected in
            if protected && details {
                clearPresentation()
                dismiss()
            }
        }
        .onChange(of: ObjectIdentifier(chat)) { _ in clearPresentation() }
        .onChange(of: ObjectIdentifier(chat.bookmark)) { _ in clearPresentation() }
    }

    private struct PendingErasure {
        let selection: ConversationErasure
        let bookmark: ConversationBookmark
        let fullDelete: Bool
    }

    private var deleting: Binding<Bool> {
        Binding(get: { deletion != nil }, set: { if !$0 { deletion = nil } })
    }

    // The sheet can disappear before its focus notification or the result
    // of a local write. Keep only a generic warning on this authorized route.
    @ViewBuilder private var aliasWarning: some View {
        if presented, !details, let warning = alias.warning(in: chat.bookmark) {
            HStack(spacing: 12) {
                Text(verbatim: warning).font(.footnote)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button { alias = ContactAlias.Editor() } label: {
                    Image(systemName: "xmark").frame(width: 44, height: 44)
                }
                .accessibilityLabel("Fechar aviso")
            }
            .padding(.horizontal, 12)
            .background(.regularMaterial)
            .accessibilityIdentifier("people.alias.notice")
        }
    }

    private func saveAlias() {
        guard presented, details, let snapshot = live,
              let change = alias.begin(in: snapshot, bookmark: chat.bookmark) else { return }
        writeAlias(change)
    }

    private func closeDetails() {
        guard presented else { alias = ContactAlias.Editor(); return }
        if let change = alias.dismiss(in: live, bookmark: chat.bookmark) {
            writeAlias(change)
        }
    }

    private func writeAlias(_ change: ContactAlias.Change) {
        let destination = route
        Task { @MainActor in
            guard presented, route == destination, live != nil, change.bookmark === chat.bookmark else { return }
            let failure = await chat.setContactAlias(change)
            guard presented, route == destination, live != nil, change.bookmark === chat.bookmark else { return }
            alias.finish(change, failure: failure)
        }
    }

    private func title(_ name: String, image: CGImage?) -> some View {
        Button {
            dismissKeyboard()
            details = true
        } label: {
            HStack {
                XauXatAvatar(placement: .title, image: image)
                    .padding(.trailing, 4)
                Text(verbatim: name).font(.headline).lineLimit(1)
                if chat.snapshot?.phase == .blocked {
                    Image(systemName: "hand.raised.fill").foregroundColor(.secondary)
                } else if !chat.connected || chat.receivingIssue || chat.sendingIssue ||
                            chat.snapshot?.confirmationPending == true {
                    HStack(spacing: 5) {
                        ProgressView()
                        Text(verbatim: connectionStatus).font(.caption2).foregroundColor(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .foregroundColor(scheme == .dark ? .white : .black)
            .frame(width: 220)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("people.details")
        .accessibilityValue(Text(verbatim: "Conversa local #\(chat.localNumber), \(connectionStatus)"))
        .privacySensitive()
    }

    private func startCall() {
        dismissKeyboard()
        details = false
        guard presented, live?.phase == .active, live?.inviteAccess.canCall == true,
              live?.confirmationPending == false, !chat.isConversationLocked,
              chat.liveWriting == nil, !attaching else {
            callWarning = true
            return
        }
        directory.calls.outgoing(chat, bookmark: chat.bookmark)
    }

    private var options: some View {
        HStack {
            if canStartCall {
                Button(action: startCall) { Image(systemName: "phone") }
                    .accessibilityLabel("Chamada de áudio")
                    .accessibilityIdentifier("call.start")
            } else {
                Menu { filters } label: {
                    Image(systemName: contentFilter == nil ? "photo.on.rectangle" : "photo.on.rectangle.fill")
                }
                .accessibilityLabel("Filtrar mensagens")
            }
            Menu {
                Button(action: startSearch) { Label("Pesquisar", systemImage: "magnifyingglass") }
                Button { showingRetention = true } label: {
                    Label("Apagar automaticamente", systemImage: "clock.arrow.circlepath")
                }
                .disabled(live?.localRetention == nil || live?.chatDeleted != false || !chat.canEraseMessage)
                Button(action: chat.toggleMute) { Label(chat.mute.title, systemImage: chat.mute.icon) }
                    .disabled(chat.changingMute)
                    .accessibilityIdentifier("message.mute")
                if canStartCall {
                    Divider()
                    filters
                }
                if chat.waitingForTor && !chat.connected {
                    Divider()
                    Button { chat.startTor() } label: {
                        Label("Voltar a ligar ao Tor", systemImage: "arrow.clockwise")
                    }
                    .disabled(chat.busy)
                }
            } label: { Image(systemName: "ellipsis") }
            .accessibilityLabel("Mais opções")
            .accessibilityIdentifier("message.options")
        }
        .tint(champagne)
    }

    private var canStartCall: Bool {
        live?.phase == .active && live?.inviteAccess.canCall == true &&
        live?.confirmationPending == false && directory.calls.current == nil
    }

    @ViewBuilder private var filters: some View {
        ForEach(XauDirectContentFilter.allCases, id: \.self) { type in
            if type == .images || type == .links || live?.rows.contains(where: type.matches) == true {
                Button {
                    if contentFilter != type {
                        contentFilter = type
                        searching = true
                        query = ""
                    }
                } label: {
                    Label(type.label, systemImage: contentFilter == type ? type.iconFilled : type.icon)
                }
            }
        }
        if contentFilter != nil {
            Button(action: clearSearch) {
                Label("Todas as mensagens", systemImage: "bubble.left.and.text.bubble.right")
            }
        }
    }

    private func notImplemented() {
        guard live != nil else { return }
        unavailable = true
    }

    private func startSearch() {
        guard live != nil else { return }
        composing = false
        searching = true
        finding = true
    }

    private func clearPresentation() {
        clearWebPreview()
        livePrompt = nil
        chat.pauseLive(for: route)
        clearTimedPresentation()
        details = false
        showingRetention = false
        showingReport = false
        selection = nil
        removingSelection = false
        callWarning = false
        alias = ContactAlias.Editor()
        messageInfo = nil
        forwarding = nil
        fileSheet = nil
        codeText = nil
        sharing?.cancel()
        sharing = nil
        deletion = nil
        unavailable = false
        clearSearch()
    }

    private func clearTimedPresentation() {
        timedPrompt = nil
        customTime = nil
        attaching = false
    }

    private var connectionStatus: String {
        if chat.snapshot?.phase == .blocked { return "Contacto bloqueado" }
        if !chat.connected { return "A ligar ao Tor…" }
        if chat.receivingIssue || chat.sendingIssue { return "A recuperar ligação…" }
        if chat.snapshot?.confirmationPending == true { return "A enviar confirmação…" }
        return "Tor ligado"
    }

    private func blockedFooter(pending: Bool) -> some View {
        VStack(spacing: 6) {
            Label("Contacto bloqueado", systemImage: "hand.raised.fill")
                .font(.subheadline.weight(.medium))
            if pending {
                Text("O servidor ainda não confirmou a remoção desta ligação.")
                    .font(.footnote).foregroundColor(.secondary)
                Button("Tentar novamente") {
                    Task { await chat.retryBlockedQueue() }
                }
                .disabled(chat.busy)
                .accessibilityIdentifier("people.block.retry")
            }
        }
        .multilineTextAlignment(.center)
        .padding(12)
        .frame(maxWidth: .infinity)
        .background(.regularMaterial)
    }

    private func dismissKeyboard() {
        composing = false
        finding = false
    }

    private func clearSearch() {
        dismissKeyboard()
        searching = false
        contentFilter = nil
        query = ""
    }

    private var searchBar: some View {
        HStack {
            Image(systemName: "magnifyingglass").foregroundColor(.secondary)
            TextField(contentFilter?.searchPlaceholder ?? "Pesquisar mensagens", text: $query)
                .focused($finding)
                .onAppear { finding = true }
                .accessibilityIdentifier("message.search")
            Button("Cancelar") { clearSearch() }
        }
        .padding(12)
        .background(.regularMaterial)
    }

    private func messageActions(for bookmark: ConversationBookmark) -> MessageActionSet {
        let canSelect = chat.canSelectMessage
        func select(_ id: XauHistory.Message.RowID) {
            guard presented, scene == .active, !removingSelection, chat.canEraseMessage,
                  chat.bookmark === bookmark, let message = live?.rows.first(where: { $0.rowID == id }),
                  selection != nil || ConversationErasure(message) != nil else { return }
            if selection == nil {
                dismissKeyboard()
                clearSearch()
                selection = ConversationSelection(bookmark)
            }
            guard selection?.session === bookmark else { return }
            selection?.toggle(message)
        }
        func forward(_ selection: ConversationExport) {
            guard presented, !details, messageInfo == nil, !unavailable, forwarding == nil,
                  sharing == nil, deletion == nil, chat.canSelectMessage, !chat.isConversationLocked,
                  chat.bookmark === bookmark, let rows = live?.rows,
                  selection.forward(in: rows) != nil else { return }
            dismissKeyboard()
            forwarding = ForwardSelection(bookmark: bookmark, message: selection)
        }
        func erase(_ selection: ConversationErasure) {
            guard presented, chat.bookmark === bookmark, chat.canEraseMessage, !details,
                  messageInfo == nil, !unavailable, sharing == nil, deletion == nil,
                  let rows = live?.rows, selection.command(in: rows) != nil else { return }
            dismissKeyboard()
            deletion = PendingErasure(selection: selection, bookmark: bookmark,
                                      fullDelete: live?.preferences?.fullDelete?.forUser == true)
        }
        func react(_ change: ConversationReactions.Change) {
            Task { @MainActor in
                guard presented, live != nil, !details, messageInfo == nil, !unavailable else { return }
                await chat.react(change, in: bookmark)
            }
        }
        func reveal(_ id: XauHistory.Message.RowID) async -> String? {
            guard reading, chat.bookmark === bookmark else { return nil }
            let value = await chat.reveal(id, in: bookmark)
            return reading && chat.bookmark === bookmark ? value : nil
        }
        func openTimed(_ id: XauHistory.Message.RowID, _ permit: ConversationTimed.ReadPermit) async -> ConversationTimed.Opened? {
            guard reading, chat.bookmark === bookmark else { return nil }
            let result = await chat.openTimed(id, for: route, in: bookmark, permit: permit)
            return reading && chat.bookmark === bookmark ? result : nil
        }
        return MessageActionSet(
            reply: canSelect ? replyTo : nil,
            forward: canSelect && !chat.isConversationLocked && chat.snapshot?.confirmationPending == false ? forward : nil,
            edit: canSelect ? editMessage : nil, information: showInformation,
            react: canSelect ? react : nil,
            erase: chat.canEraseMessage ? erase : nil,
            reveal: reading && !chat.busy ? reveal : nil,
            openTimed: reading && chat.canReadTimed ? openTimed : nil,
            reactionContact: {
                XauReactionContact(chat: chat, bookmark: bookmark) {
                    guard presented, live != nil, chat.bookmark === bookmark, messageInfo == nil else { return }
                    dismissKeyboard()
                    details = true
                }
            },
            openAttachment: { id in
                guard reading, !chat.busy else { return }
                if let source = chat.codeFileInfo(id, for: route, in: bookmark) {
                    guard source.available, let owner = chat.codeFileOwner(for: route, in: bookmark) else { return }
                    dismissKeyboard()
                    fileSheet = XauAttachmentSelection(route: route, bookmark: bookmark,
                                                       action: .protectedFile(source, owner: owner))
                    return
                }
                guard chat.fileInfo(id, for: route, in: bookmark)?.canPresent(id) == true else { return }
                dismissKeyboard()
                fileSheet = XauAttachmentSelection(route: route, bookmark: bookmark, action: .open(id))
            },
            inlineMedia: { id, file, caption in
                guard reading, file.offersInlineAction(caption: caption) else { return nil }
                @MainActor func current() -> Bool {
                    reading && chat.fileInfo(id, for: route, in: bookmark) == file &&
                        live?.rows.first(where: { $0.rowID == id })?.text == caption
                }
                guard current() else { return nil }
                let access = chat.expressions(for: route).map { scope in
                    XauStickerAccess(scope: scope) {
                        current() && chat.expressions(for: route) === scope
                    }
                }
                return XauInlineMedia(sticker: access) {
                    guard current() else { throw PairedFailure.closed }
                    let data = try await chat.readFile(id, for: route, in: bookmark)
                    guard current() else { throw PairedFailure.closed }
                    return data
                }
            },
            openCodeText: { id in
                guard reading else { return }
                showCodeText(in: bookmark, row: id)
            },
            report: {
                guard presented, scene == .active, chat.bookmark === bookmark, live != nil,
                      !details, messageInfo == nil, !unavailable, sharing == nil, deletion == nil else { return }
                dismissKeyboard()
                showingReport = true
            },
            selected: selection?.ids,
            select: chat.canEraseMessage && !removingSelection ? select : nil
        )
    }

    private func showCodeText(in bookmark: ConversationBookmark, row: XauHistory.Message.RowID? = nil) {
        guard presented, scene == .active, !details, messageInfo == nil, forwarding == nil,
              sharing == nil, deletion == nil, codeText == nil, fileSheet == nil,
              livePrompt == nil, timedPrompt == nil, customTime == nil, chat.liveWriting == nil else { return }
        guard let request = chat.selectCodeText(for: route, in: bookmark, row: row) else { return }
        clearSearch()
        dismissKeyboard()
        codeText = request
    }

    private func replyTo(_ id: XauHistory.Message.RowID) {
        guard presented, live != nil, chat.beginReply(id) else { return }
        if searching { clearSearch() }
        composing = true
    }

    private func editMessage(_ id: XauHistory.Message.RowID) {
        guard presented, live != nil, chat.beginEditing(id) else { return }
        if searching { clearSearch() }
        composing = true
    }

    private func showInformation(_ id: XauHistory.Message.RowID) {
        guard presented, !chat.busy, live?.rows.contains(where: { $0.rowID == id }) == true else { return }
        dismissKeyboard()
        messageInfo = MessageSelection(conversation: chat.subscriptionID, bookmark: chat.bookmark, row: id)
    }

    private func clearWebPreview() {
        loadingPreview = nil
        approvedPreview = nil
    }

    private func currentPreview(_ selection: XauWebPreview.Selection) -> Bool {
        presented && live?.phase == .active && chat.messageEdit == nil && chat.liveWriting == nil &&
        selection.current(scope: ObjectIdentifier(chat.bookmark), route: route,
                          reply: chat.replySession, text: chat.draft)
    }

    private var includedPreview: XauWebPreview? {
        guard let approvedPreview, currentPreview(approvedPreview.selection) else { return nil }
        return approvedPreview.card
    }

    @available(iOS 17.0, *)
    @ViewBuilder private var previewBar: some View {
        if let card = includedPreview {
            HStack {
                XauWebCard(value: card)
                Button { clearWebPreview() } label: {
                    Image(systemName: "xmark.circle.fill").font(.title2)
                }
                .accessibilityLabel("Remover prévia")
            }
            .padding(.horizontal, 12).privacySensitive()
        } else if chat.messageEdit == nil, let choice = XauWebPreview.Selection(
            scope: ObjectIdentifier(chat.bookmark), route: route, reply: chat.replySession, text: chat.draft
        ) {
            Button {
                guard reading, livePrompt == nil, currentPreview(choice) else { return }
                dismissKeyboard()
                loadingPreview = choice
            } label: {
                HStack {
                    Label("Pré-visualizar pelo Tor", systemImage: "link")
                    Spacer()
                    Text(verbatim: choice.target.host).lineLimit(1).truncationMode(.middle)
                }
                .font(.footnote).padding(10).background(.regularMaterial)
            }
            .privacySensitive()
            .accessibilityIdentifier("linkPreview.request")
        }
    }

    private var idleComposer: some View {
        let offer = chat.liveOffer(for: route)
        return VStack(spacing: 0) {
            if let offer, offer.resuming != nil {
                HStack {
                    Label("Mensagem em direto em pausa", systemImage: "bolt.fill")
                    Spacer()
                    Button("Retomar") { requestLive(offer) }
                        .accessibilityIdentifier("composer.live.resume")
                }
                .font(.footnote).padding(10).background(.regularMaterial)
            }
            if #available(iOS 17.0, *) { previewBar }
            composer(liveOffer: offer)
        }
        .sheet(item: $loadingPreview) { choice in
            if #available(iOS 17.0, *), currentPreview(choice), loadingPreview?.id == choice.id {
                XauWebPreviewSheet(target: choice.target) { card in
                    guard currentPreview(choice), loadingPreview?.id == choice.id,
                          choice.target.id == card.uri, card.matches(choice.text) else { return }
                    approvedPreview = (choice, card)
                }
            }
        }
        .onChange(of: chat.draft) { _ in clearWebPreview() }
        .onChange(of: chat.replySession) { _ in clearWebPreview() }
        .onChange(of: chat.messageEdit?.session) { _ in clearWebPreview() }
        .onDisappear { clearWebPreview() }
        .alert("Mensagem em direto", isPresented: Binding(
            get: { livePrompt != nil }, set: { if !$0 { livePrompt = nil } }
        ), presenting: livePrompt) { selection in
            Button("Iniciar") { activateLive(selection) }
            Button("Cancelar", role: .cancel) {}
        } message: { _ in
            Text("O contacto vai ver o texto que já escreveste e receber atualizações à medida que escreves. Toca no visto para concluir.")
        }
    }

    private func requestLive(_ offer: ConversationLive.Offer) {
        guard reading, route == offer.route, chat.bookmark === offer.bookmark else { return }
        if liveWarningSeen || offer.resuming != nil { activateLive(offer) }
        else { livePrompt = offer }
    }

    private func activateLive(_ offer: ConversationLive.Offer) {
        guard reading, route == offer.route, chat.beginLive(offer) else { return }
        liveWarningSeen = true
        composing = true
    }

    private func composer(liveOffer: ConversationLive.Offer?) -> some View {
        let session = chat.messageEdit?.session
        let reply = chat.replySession
        let bookmark = chat.bookmark
        let start: (() -> Void)?
        if let offer = liveOffer, offer.resuming == nil {
            start = { requestLive(offer) }
        } else { start = nil }
        let upload: ((XauPickedAttachment) async throws -> Void)? = chat.access?.fileTransfersEnabled == true ? { file in
            guard presented, live?.phase == .active, chat.bookmark === bookmark, fileSheet == nil,
                  !details, !searching else { throw PairedFailure.closed }
            guard chat.canAttach else { throw PairedFailure.full }
            try await chat.upload(file, caption: "", for: route, in: bookmark, replyingTo: reply)
        } : nil
        let pick: (([XauPickedAttachment]) -> Void)? = chat.canAttach ? { files in
            guard presented, live?.phase == .active, chat.bookmark === bookmark, chat.canAttach,
                  fileSheet == nil, !details, !searching, chat.replySession == reply,
                  reply == nil || files.count == 1, let first = files.first,
                  XauAttachmentBatch.accepts(files) else { return }
            dismissKeyboard()
            let action: XauAttachmentSelection.Action = files.count == 1 ? .send(first) : .batch(files)
            fileSheet = XauAttachmentSelection(route: route, bookmark: bookmark, action: action, reply: reply)
        } : nil
        let draft = Binding<String>(get: {
            guard live != nil, chat.messageEdit?.session == session else { return "" }
            return chat.messageEdit?.text ?? chat.draft
        }, set: { value in
            // Delayed input from a dismissed editor must never become a new message.
            guard live != nil, chat.messageEdit?.session == session else { return }
            if let session { chat.updateEdit(value, session: session) }
            else { chat.draft = value }
        })
        return XauConversationComposer(draft: draft, focus: $composing, canSend: chat.canSend,
                                       submit: { submit(session: session, reply: reply) }, unavailable: notImplemented,
                                       original: chat.messageEdit?.original,
                                       cancelEdit: { if let session { chat.cancelEdit(session: session) } },
                                       reply: chat.replyPreview, replySession: reply,
                                       cancelReply: { if let reply { chat.cancelReply(session: reply) } },
                                       timed: chat.canSendTimed ? selectTimed : nil,
                                       startLive: start,
                                       protectText: { showCodeText(in: bookmark) },
                                       expressions: chat.expressions(for: route), transfers: chat.transfers,
                                       sendExpression: upload,
                                       allowSounds: live?.preferences?.voice?.forUser != false,
                                       allowLargeDocuments: true,
                                       covering: { attaching = $0 }, pickAttachment: pick,
                                       sendVoice: live?.preferences?.voice?.forUser == false ? nil : upload,
                                       protectVoice: { clip in
                                           guard presented, live?.phase == .active, chat.bookmark === bookmark, chat.canAttach,
                                                 fileSheet == nil, !details, !searching, chat.replySession == nil,
                                                 clip.kind == "voice", clip.single == nil,
                                                 live?.preferences?.voice?.forUser != false else { return false }
                                           dismissKeyboard()
                                           fileSheet = XauAttachmentSelection(route: route, bookmark: bookmark,
                                                                              action: .send(clip), requiresCode: true)
                                           return true
                                       })
            // Replace the editor as well as its binding. Undo and marked
            // text must not cross from an edit to the restored draft.
            .id(session)
            .id(ObjectIdentifier(bookmark))
            .disabled(chat.messageEdit?.saving == true || chat.savingReply)
            .modifier(XauTimedOptions(prompt: $timedPrompt, custom: $customTime,
                                      suggestion: live?.timedMessages?.ttl, enabled: chat.canSendTimed,
                                      send: sendTimed))
    }

    private func selectTimed() {
        guard presented, live != nil, let selection = chat.selectTimed(for: route) else { return }
        clearSearch()
        timedPrompt = selection
    }

    private func sendTimed(_ selection: ConversationTimed.Selection, _ seconds: Int) {
        guard presented, live != nil, route == selection.route else { return }
        chat.enqueueTimed(selection, seconds: seconds)
    }

    private func submit(session: UUID?, reply: UUID?) {
        guard timedPrompt == nil, customTime == nil, loadingPreview == nil, live != nil, chat.messageEdit?.session == session,
              chat.replySession == reply, chat.canSend else { return }
        if searching { clearSearch() }
        if let session { chat.saveEdit(session: session) }
        else {
            chat.enqueue(reply: reply, preview: includedPreview)
            clearWebPreview()
        }
    }
}

enum XauDirectContentFilter: String, CaseIterable {
    case images = "image", videos = "video", voice, files = "file", links

    var label: LocalizedStringKey {
        switch self {
        case .images: "Imagens"
        case .videos: "Vídeos"
        case .voice: "Mensagens de voz"
        case .files: "Ficheiros"
        case .links: "Ligações"
        }
    }

    var searchPlaceholder: LocalizedStringKey {
        switch self {
        case .images: "Pesquisar imagens"
        case .videos: "Pesquisar vídeos"
        case .voice: "Pesquisar mensagens de voz"
        case .files: "Pesquisar ficheiros"
        case .links: "Pesquisar ligações"
        }
    }

    var icon: String {
        switch self {
        case .images: "photo"
        case .videos: "video"
        case .voice: "mic"
        case .files: "doc"
        case .links: "link"
        }
    }

    var iconFilled: String { self == .links ? icon : icon + ".fill" }

    func matches(_ row: XauHistory.Message) -> Bool {
        guard row.timed == nil, !row.markedDeleted else { return false }
        if self != .links { return row.attachment?.kind == rawValue }
        guard !row.live, row.codeText == nil, row.attachment?.restricted != true else { return false }
        if row.webPreview != nil { return true }
        return MessageFormatting.parse(row.displayText).contains { part in
            part.style == .plain && MessageLinks.parse(part.text).contains { $0.target != nil }
        }
    }
}

private struct ConversationHistory: View {
    @ObservedObject var chat: PairedConversation
    let bookmark: ConversationBookmark
    let rows: [XauHistory.Message]
    let nameChanges: [ContactNameChange]
    let query: String
    let filter: XauDirectContentFilter?
    let composing: Bool
    let reading: Bool
    let dismissKeyboard: () -> Void
    let closeSearch: () -> Void
    let unavailable: () -> Void
    @State private var navigation = UUID()
    private var filtering: Bool { !query.isEmpty || filter != nil }

    var body: some View {
        // Cancelling search keeps the original scroll view, including the
        // offset inside a long bubble. Only an explicit result tap reopens it.
        ZStack {
            ConversationTimeline(rows: rows, nameChanges: nameChanges, query: "", composing: composing,
                                 covered: filtering, dismissKeyboard: dismissKeyboard,
                                 allowQuoteMedia: reading && !filtering, tail: reading ? chat.unreadTail : nil, bookmark: bookmark,
                                 unread: chat.unreadCount, markRead: { tail in
                                     guard reading, !filtering else { return }
                                     chat.markVisible(tail, in: bookmark)
                                 }, openQuote: openQuote, unavailable: unavailable)
                .id(navigation)
                .opacity(filtering ? 0 : 1)
                .allowsHitTesting(!filtering)
                .accessibilityHidden(filtering)
            if filtering {
                ConversationTimeline(rows: filter.map { rows.filter($0.matches) } ?? rows,
                                     query: query, composing: composing,
                                     covered: false, dismissKeyboard: dismissKeyboard,
                                     openResult: openResult, openQuote: openQuote, unavailable: unavailable)
                    .id(filter)
            }
        }
    }

    private func openResult(_ id: XauHistory.Message.RowID) {
        guard let snapshot = chat.messages(in: bookmark),
              let row = snapshot.rows.first(where: { $0.rowID == id }),
              filter?.matches(row) != false else { return }
        if query.isEmpty {
            guard filter != nil else { return }
            bookmark.record(id, atEnd: false, covered: false)
        } else {
            guard bookmark.openResult(id, in: snapshot.rows, query: query) else { return }
        }
        navigation = UUID()
        closeSearch()
    }

    private func openQuote(_ source: XauHistory.Message.RowID, _ target: XauHistory.Message.RowID) -> Bool {
        guard let snapshot = chat.messages(in: bookmark),
              bookmark.openQuote(from: source, target: target, in: snapshot.rows) else { return false }
        dismissKeyboard()
        if filtering {
            navigation = UUID()
            closeSearch()
            return false
        }
        return true
    }
}

// A cell never owns a second copy of the message. The controller stores only
// direction-aware IDs and layout metadata, newest first as in ChatView.
struct XauDirectTimelineItem: Identifiable, Hashable {
    let id: ConversationEntry.ID
    let date: Date?
    let day: Date?
    let closes: Bool
    let timed: Bool
    let unread: Bool

    static func newestFirst(_ entries: ConversationEntry.History, unread: Int, showDates: Bool) -> [Self] {
        let shown = Array(entries)
        let closing = XauMessageGrouping.closing(shown)
        let days = showDates ? XauDateSeparators.starting(shown) : [:]
        var remaining = unread - entries.rows.lazy.filter { $0.unopenedTimer }.count
        return shown.reversed().map { entry in
            let row = entry.message
            let incoming = row?.state == .received && row?.timed == nil && remaining > 0
            if incoming { remaining -= 1 }
            return Self(id: entry.id, date: entry.date, day: days[entry.id],
                        closes: closing.contains(entry.id), timed: row?.timed != nil,
                        unread: incoming || row?.unopenedTimer == true)
        }
    }
}

private final class FloatingButtonModel: ObservableObject {
    @Published var date: Date?
    @Published var isDateVisible = false
    @Published var unreadAbove = 0
    @Published var unreadBelow = 0
    private var hideDateWorkItem: DispatchWorkItem?
    private var previousOffset: CGFloat?

    @MainActor func update(_ scroll: EndlessScrollView<XauDirectTimelineItem>, atEnd: Bool, reduceMotion: Bool) {
        let state = scroll.listState
        let above = state.items.dropFirst(state.lastVisibleItemIndex + 1).lazy.filter { $0.unread }.count
        let below = state.items.prefix(state.firstVisibleItemIndex).lazy.filter { $0.unread }.count
        if above != unreadAbove { unreadAbove = above }
        if below != unreadBelow { unreadBelow = below }
        guard previousOffset != scroll.contentOffset.y else { return }
        previousOffset = scroll.contentOffset.y
        hideDateWorkItem?.cancel()
        let animation: Animation? = reduceMotion ? nil : .default
        guard let day = state.visibleItems.last?.item.date,
              !atEnd, !Calendar.current.isDateInToday(day) else {
            hideDateWorkItem = nil
            if isDateVisible { withAnimation(animation) { isDateVisible = false } }
            return
        }
        let start = Calendar.current.startOfDay(for: day)
        if date != start { date = start }
        if !isDateVisible { withAnimation(animation) { isDateVisible = true } }
        let item = DispatchWorkItem { [weak self] in
            withAnimation(animation) { self?.isDateVisible = false }
            self?.hideDateWorkItem = nil
        }
        hideDateWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: item)
    }

    func resetDate() {
        hideDateWorkItem?.cancel()
        hideDateWorkItem = nil
        previousOffset = nil
        date = nil
        isDateVisible = false
    }
}

private final class TimedCellPositions: ObservableObject {
    @Published var origins: [ConversationEntry.ID: CGFloat] = [:]
}

private struct TimedCell: View {
    @ObservedObject var positions: TimedCellPositions
    let row: XauHistory.Message
    let timer: ConversationTimed
    let viewport: Namespace.ID
    let height: CGFloat

    var body: some View {
        XauTimedMessage(row: row, timer: timer, viewport: viewport, height: height,
                        cellOrigin: positions.origins[.text(row.rowID)])
    }
}

private struct ConversationTimeline: View {
    @Environment(\.self) private var environment
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.messageActions) private var actions
    let tail: ConversationReadMarker.Tail?
    let entries: ConversationEntry.History
    private var lastMessage: XauHistory.Message? { entries.rows.last }
    let query: String
    let composing: Bool
    let covered: Bool
    let allowQuoteMedia: Bool
    let dismissKeyboard: () -> Void
    let bookmark: ConversationBookmark?
    let unread: Int
    let markRead: ((ConversationReadMarker.Tail) -> Void)?
    let openResult: ((XauHistory.Message.RowID) -> Void)?
    let openQuote: (XauHistory.Message.RowID, XauHistory.Message.RowID) -> Bool
    let unavailable: () -> Void
    @Namespace private var viewport
    @State private var scrollView = EndlessScrollView<XauDirectTimelineItem>(frame: .zero)
    @State private var timedPositions = TimedCellPositions()
    @State private var following = true
    @StateObject private var indicator = FloatingButtonModel()
    @State private var marked: ConversationReadMarker.Tail?

    init(rows: [XauHistory.Message], nameChanges: [ContactNameChange] = [],
         query: String, composing: Bool, covered: Bool,
         dismissKeyboard: @escaping () -> Void, allowQuoteMedia: Bool = false,
         tail: ConversationReadMarker.Tail? = nil,
         bookmark: ConversationBookmark? = nil, unread: Int = 0,
         markRead: ((ConversationReadMarker.Tail) -> Void)? = nil,
         openResult: ((XauHistory.Message.RowID) -> Void)? = nil,
         openQuote: @escaping (XauHistory.Message.RowID, XauHistory.Message.RowID) -> Bool,
         unavailable: @escaping () -> Void) {
        self.tail = tail
        let entries = ConversationEntry.ordered(rows, changes: nameChanges, query: query)
        self.entries = entries
        self.query = query
        self.composing = composing
        self.covered = covered
        self.allowQuoteMedia = allowQuoteMedia
        self.dismissKeyboard = dismissKeyboard
        self.bookmark = bookmark
        self.unread = unread
        self.markRead = markRead
        self.openResult = openResult
        self.openQuote = openQuote
        self.unavailable = unavailable
    }

    var body: some View {
        let items = XauDirectTimelineItem.newestFirst(entries, unread: unread, showDates: openResult == nil)
        let opening = (bookmark?.opening(entries: entries, unread: unread)).map { entries.count - 1 - $0 }
        return GeometryReader { area in
            let size = area.size
            ZStack(alignment: .bottomTrailing) {
                ScrollRepresentable(scrollView: scrollView, items: items, opening: opening,
                                    following: following, covered: covered, query: query,
                                    onLayout: updateViewport, onBeginDragging: dismissKeyboard) { index, item in
                    let entry = entries[entries.count - 1 - index]
                    let showTail = entry.message.map { message in
                        !message.markedDeleted && message.attachment?.hidesTail(caption: message.text) != true
                    } ?? false
                    return VStack(spacing: 0) {
                        if let day = item.day {
                            XauDateSeparator(date: day)
                        }
                        Group {
                            switch entry {
                            case .text(let message): bubble(message, height: size.height)
                            case .rename(let change): XauContactNameChange(change: change)
                            }
                        }
                        .padding(.bottom, XauMessageGrouping.gap(closes: item.closes))
                    }
                    .padding(.horizontal, 16)
                    .frame(width: size.width)
                    .coordinateSpace(name: viewport)
                    .environment(\.xauBubbleTail, item.closes && showTail)
                    .environment(\.xauBubbleWidth, XauMessageGrouping.width(in: size.width))
                    // Hosting cells are separate SwiftUI trees. Forward the current
                    // actions, export capability, link handler, theme and scene.
                    .environment(\.self, environment)
                    .id(item.id)
                }
                .contentShape(Rectangle())
                .onTapGesture(perform: dismissKeyboard)
                if entries.isEmpty {
                    Text(openResult == nil ? "Sem mensagens" : "Sem resultados")
                        .font(.callout)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(.thinMaterial, in: Capsule())
                        .padding(.bottom, 12)
                        .frame(maxWidth: .infinity)
                }
                floatingButtons
            }
        }
        .onDisappear(perform: indicator.resetDate)
    }

    private func updateViewport(_ scroll: EndlessScrollView<XauDirectTimelineItem>) {
        guard scroll === scrollView, !covered else { return }
        let height = scroll.bounds.height
        var position = ConversationViewport(atEnd: entries.isEmpty)
        var visibleTail: ConversationReadMarker.Tail?
        var origins: [ConversationEntry.ID: CGFloat] = [:]
        for cell in scroll.listState.visibleItems {
            let frame = cell.view.frame.offsetBy(dx: 0, dy: -scroll.contentOffset.y)
            position.combine(.init(entry: cell.item.id, minY: frame.minY, maxY: frame.maxY, height: height))
            if cell.item.timed { origins[cell.item.id] = frame.minY }
            if cell.index == 0 { position.combine(.init(end: frame.maxY, height: height)) }
            let end = frame.maxY - XauMessageGrouping.gap(closes: cell.item.closes)
            if let visible = cell.item.id.visibleTail(tail, last: lastMessage?.rowID, end: end, height: height) {
                visibleTail = visible
            }
        }
        if timedPositions.origins != origins { timedPositions.origins = origins }
        if following != position.atEnd { following = position.atEnd }
        bookmark?.record(entry: position.firstEntry, atEnd: position.atEnd, covered: false)
        if marked != visibleTail {
            marked = visibleTail
            if let visibleTail { markRead?(visibleTail) }
        }
        indicator.update(scroll, atEnd: position.atEnd, reduceMotion: reduceMotion)
    }

    private func circleButton<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ZStack {
            Circle()
                .foregroundColor(Color(uiColor: .tertiarySystemGroupedBackground))
                .frame(width: 44, height: 44)
            content().foregroundColor(.accentColor)
        }
    }

    private var floatingButtons: some View {
        ZStack(alignment: .top) {
            if let date = indicator.date {
                TimelineDate(date: date)
                    .padding(.vertical, 4).padding(.horizontal, 8)
                    .background(.thinMaterial)
                    .clipShape(Capsule())
                    .opacity(indicator.isDateVisible ? 1 : 0)
                    .padding(.vertical, 4)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            VStack {
                if let above = XauScrollToEnd.count(unread: indicator.unreadAbove) {
                    Button {
                        guard let index = scrollView.listState.items.lastIndex(where: { $0.unread }) else { return }
                        if reduceMotion { scrollView.scrollToItem(index) }
                        else { Task { await scrollView.scrollToItemAnimated(index) } }
                    } label: {
                        circleButton { Text(verbatim: above).font(.callout) }
                    }
                    .accessibilityLabel("Ir para a primeira mensagem por ler")
                    .accessibilityValue("\(indicator.unreadAbove) por ler")
                    .accessibilityIdentifier("message.firstUnread")
                }
                Spacer()
                if !following && !entries.isEmpty {
                    Button { scrollView.scrollToBottomAnimated() } label: {
                        circleButton {
                            if let count = XauScrollToEnd.count(unread: indicator.unreadBelow) {
                                Text(verbatim: count).font(.callout)
                            } else {
                                Image(systemName: "chevron.down")
                            }
                        }
                    }
                    .accessibilityLabel("Ir para a última mensagem")
                    .accessibilityValue(indicator.unreadBelow > 0 ? "\(indicator.unreadBelow) por ler" : "")
                    .accessibilityIdentifier("message.latest")
                }
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    @ViewBuilder private func bubble(_ message: XauHistory.Message, height: CGFloat) -> some View {
        if let selected = actions?.selected {
            let checked = selected.contains(message.rowID)
            let enabled = actions?.select != nil && (checked ||
                (selected.count < ConversationSelection.eraseLimit && ConversationErasure(message) != nil))
            HStack(spacing: 8) {
                Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                    .resizable()
                    .foregroundColor(checked ? .accentColor : Color(uiColor: .tertiaryLabel))
                    .frame(width: 24, height: 24)
                bubbleContent(message, height: height)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { if enabled { actions?.select?(message.rowID) } }
            .opacity(enabled ? 1 : 0.55)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(message.rowID.outgoing ? "Mensagem enviada" : "Mensagem recebida")
            .accessibilityValue(checked ? "Selecionada" : "Não selecionada")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { if enabled { actions?.select?(message.rowID) } }
        } else {
            bubbleContent(message, height: height)
        }
    }

    @ViewBuilder private func bubbleContent(_ message: XauHistory.Message, height: CGFloat) -> some View {
        if message.markedDeleted {
            XauMarkedMessage(row: message, unavailable: unavailable)
        } else if let timer = message.timed {
            TimedCell(positions: timedPositions, row: message, timer: timer, viewport: viewport, height: height)
        } else {
            ordinaryBubble(message)
        }
    }

    private func ordinaryBubble(_ message: XauHistory.Message) -> some View {
        let id = message.rowID
        let sticker = openResult == nil && !message.forwarded && message.quote == nil &&
            message.attachment?.inlineSticker(caption: message.text) == true
        let ordinaryMedia = message.attachment?.hidesTail(caption: message.text) == true
        // As in the original, a quote takes the place of the forwarded line.
        return Group {
            if let quote = message.quote {
                let media = XauQuoteMedia.resolve(id, in: entries.rows,
                                                  reading: allowQuoteMedia && openResult == nil && !covered)
                XauQuotedBubble(outgoing: id.outgoing, media: media) {
                    XauQuotedText(quote: quote) { target in
                        guard openQuote(id, target) else { return }
                        Task { @MainActor [weak scrollView] in
                            guard let scrollView, let index = scrollView.listState.items.firstIndex(where: {
                                $0.id == .text(target)
                            }) else { return }
                            if reduceMotion { scrollView.scrollToItem(index) }
                            else { await scrollView.scrollToItemAnimated(index) }
                        }
                    }
                } content: { bubbleText(message, sticker: sticker) }
            } else if message.forwarded {
                XauBubbleHeader(outgoing: id.outgoing) { XauForwardedLine() } content: {
                    bubbleText(message, sticker: sticker)
                }
            } else {
                bubbleText(message, sticker: sticker)
            }
        }
        .modifier(ChatBubbleStyle(outgoing: id.outgoing, unavailable: unavailable, rowID: id,
                                  editable: message.canEdit(), replyable: message.canReply,
                                  selection: ConversationReactions.Selection(message),
                                  export: ConversationExport(message),
                                  attachmentForward: ConversationExport(message, part: .attachment),
                                  erasure: ConversationErasure(message), sticker: sticker,
                                  sending: id.outgoing && !ordinaryMedia && (message.state == .sending || message.state == .queued),
                                  bareEmoji: !id.outgoing && emoji(message) != nil,
                                  interactive: message.attachment != nil || message.quote != nil))
        .environment(\.xauBubbleSent, message.bubbleSent(outgoing: id.outgoing))
    }

    @ViewBuilder private func bubbleText(_ message: XauHistory.Message, sticker: Bool) -> some View {
        if let openResult {
            let id = message.rowID
            messageText(message, sticker: sticker)
                .contentShape(Rectangle())
                .onTapGesture { openResult(id) }
                .accessibilityAddTraits(.isButton)
                .accessibilityHint("Abrir mensagem na conversa")
                .accessibilityAction { openResult(id) }
        } else {
            messageText(message, sticker: sticker)
        }
    }

    private func emoji(_ message: XauHistory.Message) -> XauEmojiText? {
        guard message.attachment == nil, !message.live, !message.forwarded, message.quote == nil,
              message.codeText == nil, message.webPreview == nil else { return nil }
        return XauEmojiText(message.displayText)
    }

    // Layout of FramedItemView in the original: a sent message has its
    // metadata on a line of its own, a received one has it over the end of
    // the last line of text, which keeps blank room for it.
    private func messageText(_ message: XauHistory.Message, sticker: Bool) -> some View {
        let meta = XauMessageMeta(message)
        let code = openResult == nil && message.codeText != nil && actions?.openCodeText != nil
        let text = !code && ((message.attachment?.name != message.text && message.attachment?.code_lock == nil)
                             || openResult != nil)
        let links = openResult == nil && !message.live && !message.markedDeleted && message.timed == nil &&
            message.attachment?.restricted != true
        let overlaid = XauMessageMeta.overlays(received: message.state == .received, sticker: sticker,
                                               empty: meta.isEmpty, text: text ? message.displayText : nil,
                                               card: links && message.webPreview != nil)
        let reserve = overlaid ? meta.reserve : ""
        return XauBubbleContent(meta: meta, overlaid: overlaid, sticker: sticker, emoji: emoji(message)) {
                if message.live {
                    Label("Em direto", systemImage: "bolt.fill")
                        .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        .accessibilityIdentifier("message.live")
                }
                if let file = message.attachment, openResult == nil {
                    XauFileBubble(file: file, id: message.rowID, caption: message.text)
                }
                if code, let open = actions?.openCodeText {
                    XauCodeTextButton { open(message.rowID) }
                } else if text {
                    if links {
                        XauMessageLinks(text: message.displayText, reserve: reserve)
                            .fixedSize(horizontal: false, vertical: true)
                        if let preview = message.webPreview {
                            XauWebCard(value: preview).accessibilityIdentifier("linkPreview.message")
                        }
                    } else {
                        (Text(verbatim: MessageFormatting.preview(message.displayText, truncated: message.live))
                            + Text(verbatim: reserve).font(.caption))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
        }
    }
}

/// Content of a bubble with its metadata at the bottom trailing corner.
/// Overlaid metadata sits on the last line of text, which must reserve room
/// for it; otherwise it takes a line of its own.
// EmojiItemView and Emoji.swift in XauXat 0.0.1. See ios/NOTICE.md.
struct XauEmojiText: View {
    private let value: String
    private let size: CGFloat

    init?(_ text: String) {
        guard let size = XauChatShape.emojiSize(text) else { return nil }
        self.size = size
        self.value = text.trimmingCharacters(in: .whitespaces)
    }

    var body: some View {
        Text(verbatim: value).font(.custom("Emoji", size: size, relativeTo: .largeTitle))
            .padding(.horizontal, 6)
    }
}

struct XauBubbleContent<Content: View>: View {
    let meta: XauMessageMeta
    let overlaid: Bool
    let sticker: Bool
    var emoji: XauEmojiText? = nil
    @ViewBuilder let content: Content

    var body: some View {
        if let emoji {
            VStack(spacing: 1) {
                emoji
                if !meta.isEmpty { row.padding(.horizontal, 12) }
            }
            .padding(.vertical, 8)
            .padding(.horizontal, -XauBubbleHeaderInset.side)
            .padding(.top, -XauBubbleHeaderInset.top)
            .padding(.bottom, -5)
        } else {
            regular
        }
    }

    private var regular: some View {
        ZStack(alignment: .bottomTrailing) {
            VStack(alignment: .leading, spacing: 2) {
                content
                // Keeps the line and the minimum width; the visible copy is aligned below.
                if !meta.isEmpty, !overlaid { row.hidden() }
            }
            .padding(.bottom, overlaid ? 1 : 0)
            if !meta.isEmpty { row }
        }
    }

    private var row: some View {
        HStack(spacing: 4) {
            if let status = meta.status { Text(verbatim: status) }
            if meta.edited { Image(systemName: "pencil").accessibilityLabel("Editada") }
            XauStatusMark(mark: meta.mark)
            if let time = meta.time { Text(verbatim: time) }
        }
        .font(.caption).foregroundColor(.secondary)
        .modifier(XauStickerLabel(active: sticker))
    }
}

struct ConversationWallpaper: View {
    let scheme: ColorScheme

    var body: some View {
        GeometryReader { area in
            Image("xauxat-chat-wallpaper")
                .resizable()
                .environment(\.colorScheme, scheme)
                .scaledToFill()
                .frame(width: area.size.width, height: area.size.height)
                .clipped()
        }
        .ignoresSafeArea()
        // A scaled wallpaper can extend beyond its clipped frame.
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct ChatBubbleStyle: ViewModifier {
    @Environment(\.messageActions) private var actions
    let outgoing: Bool
    let unavailable: () -> Void
    var rowID: XauHistory.Message.RowID?
    var editable = false
    var replyable = false
    var selection: ConversationReactions.Selection?
    var export: ConversationExport?
    var attachmentForward: ConversationExport?
    var erasure: ConversationErasure?
    var marked: XauMarkedMessage.Action?
    var sticker = false
    var sending = false
    var bareEmoji = false
    var interactive = false

    private var eraseAction: (() -> Void)? {
        guard let erasure, let erase = actions?.erase else { return nil }
        return { erase(erasure) }
    }

    private var selectAction: (() -> Void)? {
        guard erasure != nil, let rowID, let select = actions?.select else { return nil }
        return { select(rowID) }
    }

    private var replyAction: (() -> Void)? {
        guard replyable, let rowID, let reply = actions?.reply else { return nil }
        return { reply(rowID) }
    }

    private var forwardAction: (() -> Void)? {
        guard replyable, let selection = export ?? attachmentForward, let forward = actions?.forward else { return nil }
        return { forward(selection) }
    }

    private var editAction: (() -> Void)? {
        guard editable, let rowID, let edit = actions?.edit else { return nil }
        return { edit(rowID) }
    }

    private var information: () -> Void {
        guard let rowID, let actions else { return unavailable }
        return { actions.information(rowID) }
    }

    func body(content: Content) -> some View {
        XauReplyGesture(outgoing: outgoing, reply: replyAction) {
            content
                .modifier(XauBubbleFrame(outgoing: outgoing, sticker: sticker, bottom: 5,
                                         sending: sending, bareEmoji: bareEmoji))
                .contextMenu {
                    if let marked {
                        Button(action: marked.toggle) {
                            if marked.open {
                                Label("Ocultar", systemImage: "eye.slash")
                            } else {
                                Label("Revelar", systemImage: "eye")
                            }
                        }
                        .disabled(!marked.enabled)
                        .accessibilityIdentifier("message.reveal")
                        Button(action: information) { Label("Informação", systemImage: "info.circle") }
                        Button(role: .destructive) { eraseAction?() } label: { Label("Apagar", systemImage: "trash") }
                            .disabled(eraseAction == nil)
                            .accessibilityIdentifier("message.erase")
                    } else {
                        XauMessageActions(outgoing: outgoing, unavailable: unavailable, report: actions?.report,
                                          select: selectAction,
                                          reply: replyAction,
                                          forward: forwardAction,
                                          edit: editAction, information: information, export: export,
                                          selection: selection, react: actions?.react, erase: eraseAction)
                    }
                }
                .accessibilityElement(children: interactive ? .contain : .combine)
                .accessibilityIdentifier("message.bubble")
        } reactions: {
            if let selection, !selection.reactions.entries.isEmpty || selection.reactions.pending {
                XauReactionStrip(selection: selection)
                    .padding(.bottom, 4)
            }
        }
        .modifier(XauBubbleRow(outgoing: outgoing))
    }
}

/// Keep the same shape and colours for a disappearing text without
/// attaching a contextual preview of its contents.
/// DateSeparator of the original: the day, above the messages of that day.
private struct TimelineDate: View {
    let date: Date

    var body: some View {
        Text(verbatim: XauDateSeparators.label(date))
            .font(.callout)
            .fontWeight(.medium)
            .foregroundStyle(.secondary)
    }
}

struct XauDateSeparator: View {
    let date: Date

    var body: some View {
        TimelineDate(date: date)
            .padding(8)
            .frame(maxWidth: .infinity)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("message.day")
    }
}

private struct XauBubbleTailKey: EnvironmentKey { static let defaultValue = true }
private struct XauBubbleWidthKey: EnvironmentKey { static let defaultValue: CGFloat? = nil }

extension EnvironmentValues {
    /// Whether this row is the last of its group and draws the tail.
    var xauBubbleTail: Bool {
        get { self[XauBubbleTailKey.self] }
        set { self[XauBubbleTailKey.self] = newValue }
    }
    /// The widest a bubble gets in this conversation, when it is known.
    var xauBubbleWidth: CGFloat? {
        get { self[XauBubbleWidthKey.self] }
        set { self[XauBubbleWidthKey.self] = newValue }
    }
}

/// A bubble on its side of the row, no wider than the conversation allows.
struct XauBubbleRow: ViewModifier {
    @Environment(\.xauBubbleWidth) private var width
    let outgoing: Bool

    @ViewBuilder func body(content: Content) -> some View {
        let alignment: Alignment = outgoing ? .trailing : .leading
        if let width {
            content.frame(maxWidth: width, alignment: alignment)
                .frame(maxWidth: .infinity, alignment: alignment)
        } else {
            content.padding(outgoing ? .leading : .trailing, 46)
                .frame(maxWidth: .infinity, alignment: alignment)
        }
    }
}

struct ChatBubbleFace: ViewModifier {
    @Environment(\.xauBubbleTail) private var last
    @Environment(\.colorScheme) private var scheme
    @Environment(\.xauChatStyle) private var style
    @AppStorage(XauChatShape.roundnessKey) private var roundness = XauChatShape.defaultRoundness
    @AppStorage(XauChatShape.tailKey) private var tail = true
    @Environment(\.xauBubbleSent) private var sent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let outgoing: Bool
    /// 6 below plain content, 5 below a metadata line, as in the original.
    var bottom: CGFloat = 6
    var sending = false
    var bareEmoji = false

    func body(content: Content) -> some View {
        let shape = XauChatBubbleShape(outgoing: outgoing, roundness: roundness, tail: tail, shown: last)
        let custom = style.bubble(outgoing)
        let ink = custom.map { $0.needsLightInk ? ColorScheme.dark : .light } ?? scheme
        let fill = (custom ?? ConversationTheme.Style.bubble(dark: scheme == .dark, outgoing: outgoing,
                                                             sent: sent)).color
        content
            .environment(\.colorScheme, ink)
            .foregroundColor(ink == .dark ? .white : .black)
            .padding(.horizontal, XauBubbleHeaderInset.side)
            .padding(.top, XauBubbleHeaderInset.top)
            .padding(.bottom, bottom)
            // A strip across the top follows the corners of the bubble.
            .contentShape(.dragPreview, shape)
            .contentShape(.contextMenuPreview, shape)
            .clipShape(shape)
            .background {
                // Same curve as the original when a relay accepts the message.
                // Only the fill animates, not the text or the bubble's size.
                shape.fill(bareEmoji ? Color.clear : fill)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: sent)
                if sending { XauDeliveryPulse(shape: shape) }
            }
    }
}

// ChatDeliveryPulse from ChatItemClipShape.swift. See ios/NOTICE.md.
private struct XauDeliveryPulse: View {
    let shape: XauChatBubbleShape
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @State private var expanded = false

    var body: some View {
        let animate = !reduceMotion && phase == .active
        shape.stroke(Color(red: 159 / 255, green: 123 / 255, blue: 66 / 255), lineWidth: 1.5)
            .padding(animate && expanded ? -8 : -2)
            .opacity(animate ? (expanded ? 0.04 : 0.5) : 0.36)
            .animation(animate ? .easeOut(duration: 1.65).repeatForever(autoreverses: false) : nil, value: expanded)
            .task(id: animate) { expanded = animate }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// The glyph after the status of a sent message that needs attention. The
/// status text already says it; the glyph is decoration.
struct XauStatusMark: View {
    let mark: XauMessageMeta.Mark?

    var body: some View {
        switch mark {
        case .warning:
            Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.orange).accessibilityHidden(true)
        case .failed: Image(systemName: "multiply").foregroundColor(.red).accessibilityHidden(true)
        case nil: EmptyView()
        }
    }
}
