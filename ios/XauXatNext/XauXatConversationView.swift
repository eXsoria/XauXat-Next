// Implementação SwiftUI própria para a demonstração local do XauXat Next.
// Referência visual: eXsoria/XauXat 141caa446 (build 368), ChatView,
// ChatInfoToolbar, ComposeMessage e ThemeTypes. Sem código do motor anterior.

import SwiftUI

struct XauXatConversationView: View {
    let initialThread: DemoThread
    @Binding var inbox: DemoInbox
    private var id: String { initialThread.id }
    private var thread: DemoThread { inbox.threads.first { $0.id == id } ?? initialThread }
    private var messages: [DemoMessage] { thread.messages }
    private var writable: Bool { thread.canSend && !thread.isBlocked }

    @Environment(\.colorScheme) private var scheme
    @State private var editText = ""
    @State private var editing: UUID?
    @State private var quoting: UUID?
    @State private var editMentions: [String: String] = [:]
    @State private var allowedHost: String?
    @State private var declinedHost: String?
    @State private var live = false
    @State private var selected = Set<UUID>()
    @State private var deleting = Set<UUID>()
    @State private var forwarding = Set<UUID>()
    @State private var inspecting: DemoMessage?
    @State private var jumpID: UUID?
    @State private var limit = 40
    @State private var filter = HistoryFilter.all
    @State private var staleMention = false
    @State private var staleAction = false
    @State private var searching = false
    @State private var query = ""
    @State private var showingDetails = false
    @State private var contactDeletion: ContactDeletion?
    @Environment(\.dismiss) private var closeConversation
    @Environment(\.scenePhase) private var scenePhase
    @State private var panel: MediaPanel?
    @State private var viewing: DemoMessage?
    @State private var attachments = [DemoAsset]()
    @State private var policy = DemoMedia.Policy.normal
    @State private var code: DemoCode?
    // Keep private captions in the same short-lived view as their attachment.
    // A profile's ordinary text draft must never outlive a private photo or code.
    @State private var privateCaption: String?
    @State private var expression: DemoAsset.Kind?
    @State private var voice = DemoVoiceState()
    @State private var calling = false
    @State private var incoming = false
    @StateObject private var player = DemoPlayer()
    private var allowsVoice: Bool { writable && thread.people.options.voice }
    private var allowsCalls: Bool { writable && !thread.isVault && !thread.isGroup && thread.people.options.calls }
    private var preparingMedia: Bool { !attachments.isEmpty || voice.active || code != nil }
    private var canAttach: Bool { !live && editing == nil && !voice.active }
    @FocusState private var composing: Bool

    private var palette: XauXatPalette { XauXatPalette(scheme) }
    private var champagne: Color {
        scheme == .dark ? palette.ivory : Color(red: 146 / 255, green: 113 / 255, blue: 65 / 255)
    }
    private var draft: String {
        get { editing == nil ? (privateCaption ?? thread.draft) : editText }
        nonmutating set {
            if editing != nil {
                editText = newValue
            } else if privateCaption != nil {
                privateCaption = newValue
            } else if let i = inbox.threads.firstIndex(where: { $0.id == id }) {
                inbox.threads[i].draft = newValue
            }
        }
    }

    private var mentions: [String: String] {
        get { editing == nil ? thread.draftMentions : editMentions }
        nonmutating set {
            if editing != nil {
                editMentions = newValue
            } else if let i = inbox.threads.firstIndex(where: { $0.id == id }) {
                inbox.threads[i].draftMentions = newValue
            }
        }
    }

    private enum HistoryFilter: String, CaseIterable {
        case all = "Todas", links = "Ligações", replies = "Respostas", reactions = "Reações"
    }

    private var filtered: [DemoMessage] {
        guard searching else { return messages }
        return messages.filter { item in
            guard !item.protectedContent, query.isEmpty || item.text.localizedStandardContains(query) else { return false }
            switch filter {
            case .all: return true
            case .links: return Self.host(in: item.text) != nil
            case .replies: return item.quotedID != nil
            case .reactions: return !item.reactions.isEmpty
            }
        }
    }

    private func item(_ uuid: UUID?) -> DemoMessage? {
        messages.first(where: { $0.id == uuid && !$0.protectedContent })
    }

    var body: some View {
        conversation
            .sheet(item: $panel) { mediaPanel($0) }
            .sheet(item: $viewing) { item in
                DemoViewer(inbox: $inbox, threadID: id, messageID: item.id)
            }
            .fullScreenCover(isPresented: $calling) { DemoAudioCall(name: thread.name, incoming: incoming) }
            .onChange(of: scenePhase) { phase in
                if phase != .active { voice.pause(); player.stop() }
                if phase == .background { expression = nil; viewing = nil; calling = false }
            }
            .onChange(of: composing) { if $0 { expression = nil } }
            .onChange(of: policy) { if $0 != .normal { moveToPrivateCaption() } }
            .onDisappear {
                voice.pause()
                player.stop()
                if privateCaption != nil { clearMedia() }
            }
    }

    private var conversation: some View {
        VStack(spacing: 0) {
            if searching { searchBar }
            history
            if !selected.isEmpty {
                selectionBar
            } else if writable {
                composeContext
                if !attachments.isEmpty {
                    AttachmentStrip(assets: attachments, locked: code != nil, policy: $policy) {
                        if code == nil { privateCaption = nil }
                        attachments = []
                        policy = .normal
                    }
                }
                composer
                if expression != nil {
                    ExpressionTray(library: $inbox.expressions, kind: $expression, player: player, choose: useExpression)
                }
            } else {
                Text(thread.isBlocked ? "Contacto bloqueado" : "O envio está desativado nesta conversa.")
                    .font(.footnote).padding().frame(maxWidth: .infinity).background(.regularMaterial)
            }
        }
        .background(backdrop)
        .navigationBarHidden(false)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                HStack(spacing: 10) {
                    XauXatAvatar(name: thread.name, size: 32)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(thread.name).font(.headline)
                        Text("Demonstração local").font(.caption2).foregroundColor(.secondary)
                    }
                    .lineLimit(1)
                }
                .accessibilityElement(children: .combine)
                .contentShape(Rectangle())
                .onTapGesture {
                    if !thread.isVault { showingDetails = true }
                }
                .accessibilityAddTraits(thread.isVault ? [] : .isButton)
                .accessibilityIdentifier("people.details")
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                HStack(spacing: 16) {
                    if allowsCalls {
                        Button { startCall(incoming: false) } label: { Image(systemName: "phone") }
                            .disabled(voice.active)
                            .accessibilityIdentifier("call.start")
                            .accessibilityLabel("Chamada de áudio")
                    }
                    Menu {
                        Button {
                            composing = false
                            searching = true
                        } label: {
                            Label("Pesquisar", systemImage: "magnifyingglass")
                        }
                        Button { panel = .files } label: {
                            Label("Ficheiros", systemImage: "doc")
                        }
                        Button { panel = .share } label: {
                            Label("Simular partilha", systemImage: "square.and.arrow.up")
                        }.disabled(voice.active)
                        #if DEBUG && targetEnvironment(simulator)
                        if allowsCalls && !voice.active {
                            Button("Simular chamada recebida") { startCall(incoming: true) }
                        }
                        #endif
                        if !thread.isVault && writable && editing == nil && !preparingMedia {
                            Button { live.toggle(); composing = true } label: {
                                Label(live ? "Terminar escrita em direto" : "Escrever em direto", systemImage: "waveform")
                            }
                        }
                        if !preparingMedia, let host = Self.host(in: draft), declinedHost == host {
                            Button("Voltar a mostrar a opção de prévia") { declinedHost = nil }
                        }
                    } label: { Image(systemName: "ellipsis") }
                    .accessibilityLabel("Mais opções")
                    .accessibilityIdentifier("message.options")
                }
                .foregroundColor(champagne)
            }
        }
        .tint(champagne)
        .sheet(isPresented: $showingDetails, onDismiss: {
            defer { contactDeletion = nil }
            guard let contactDeletion, inbox.isCurrent(contactDeletion) else { return }
            if inbox.confirm(contactDeletion) { closeConversation() }
        }) {
            PeopleDetails(inbox: $inbox, id: id, instance: initialThread.people.instance) {
                contactDeletion = $0
            }
        }
        .alert("Menção indisponível", isPresented: $staleMention) {
            Button("Manter só o texto") {
                let allowed = Set(inbox.mentionCandidates(for: id).map(\.id))
                mentions = mentions.filter { allowed.contains($0.key) }
            }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Um dos membros já não está disponível. Mantém o nome como texto simples e volta a enviar quando quiseres.")
        }
        .alert("A ação deixou de estar disponível", isPresented: $staleAction) {
            Button("Fechar", role: .cancel) {}
        }
        .sheet(item: $inspecting) { MessageDetailSheet(message: $0, name: thread.name) }
        .sheet(isPresented: Binding(get: { !forwarding.isEmpty }, set: { if !$0 { forwarding.removeAll() } })) {
            ForwardMessagesSheet(destinations: inbox.forwardTargets(from: id), count: forwarding.count) { target in
                let ok = inbox.forward(forwarding, from: id, to: target)
                forwarding.removeAll()
                if ok { selected.removeAll() } else { staleAction = true }
            }
        }
        .confirmationDialog("Apagar nesta conversa?", isPresented: Binding(
            get: { !deleting.isEmpty }, set: { if !$0 { deleting.removeAll() } }
        ), titleVisibility: .visible, presenting: deleting) { ids in
            Button("Apagar para mim", role: .destructive) {
                inbox.removeMessages(ids, in: id)
                if let editing, ids.contains(editing) { cancelContext() }
                if let quoting, ids.contains(quoting) { cancelContext() }
                selected.subtract(ids)
            }
            Button("Cancelar", role: .cancel) {}
        }
    }

    @ViewBuilder private var backdrop: some View {
        if thread.isVault || thread.wallpaper == "plain" {
            palette.background.ignoresSafeArea()
        } else {
            GeometryReader { area in
                Image("xauxat-chat-wallpaper")
                    .resizable()
                    .environment(\.colorScheme, wallpaperScheme)
                    .scaledToFill()
                    .frame(width: area.size.width, height: area.size.height)
                    .clipped()
            }
            .ignoresSafeArea()
            .accessibilityHidden(true)
        }
    }

    private var wallpaperScheme: ColorScheme {
        switch thread.wallpaper {
        case "light": return .light
        case "dark": return .dark
        default: return scheme
        }
    }

    private var searchBar: some View {
        HStack {
            Image(systemName: "magnifyingglass").foregroundColor(.secondary)
            TextField("Pesquisar mensagens", text: $query)
                .accessibilityIdentifier("message.search")
            Menu {
                Picker("Filtrar", selection: $filter) {
                    ForEach(HistoryFilter.allCases, id: \.self) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
                }
            } label: {
                Image(systemName: filter == .all ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
            }
            .accessibilityLabel("Filtrar por conteúdo")
            Button("Cancelar") { endSearch() }
        }
        .padding(12)
        .background(.regularMaterial)
    }

    private func endSearch() {
        searching = false
        query = ""
        filter = .all
    }

    private var history: some View {
        let results = filtered
        let items = Array(results.suffix(limit))
        return GeometryReader { area in
            ScrollViewReader { reader in
                ScrollView {
                    VStack(spacing: 8) {
                        if results.count > limit {
                            Button("Mensagens anteriores") {
                                let anchor = items.first?.id
                                limit += 40
                                DispatchQueue.main.async {
                                    if let anchor { reader.scrollTo(anchor, anchor: .top) }
                                }
                            }
                            .font(.footnote).padding(8).background(.thinMaterial, in: Capsule())
                        }
                        if items.isEmpty {
                            Text(searching ? LocalizedStringKey("Sem resultados") : "Sem mensagens")
                                .font(.callout)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(.thinMaterial, in: Capsule())
                        }
                        ForEach(items) { message in
                            messageRow(message).id(message.id)
                        }
                        if live && !draft.isEmpty && writable {
                            Text(draft).italic().padding(10).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 15))
                                .frame(maxWidth: .infinity, alignment: .trailing)
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .frame(maxWidth: .infinity, minHeight: area.size.height, alignment: .bottom)
                    .contentShape(Rectangle())
                    .onTapGesture { composing = false }
                }
                .onAppear { reader.scrollTo("end", anchor: .bottom) }
                .onChange(of: items.last?.id) { _ in
                    if jumpID == nil { reader.scrollTo("end", anchor: .bottom) }
                }
                .onChange(of: jumpID) { id in
                    if let id {
                        reader.scrollTo(id, anchor: .center)
                        jumpID = nil
                    }
                }
                .onChange(of: area.size.height) { _ in
                    if composing { reader.scrollTo("end", anchor: .bottom) }
                }
            }
        }
    }

    private func jump(_ id: UUID) {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return }
        limit = max(limit, messages.count - index)
        endSearch()
        jumpID = id
    }

    private func messageRow(_ message: DemoMessage) -> some View {
        let replying = canReply(message)
        return HStack {
            if !selected.isEmpty {
                Image(systemName: selected.contains(message.id) ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(champagne)
            }
            VStack(alignment: message.outgoing ? .trailing : .leading, spacing: 3) {
                bubble(message)
                    .contextMenu { actions(message) }
                    .modifier(MessageSwipe(outgoing: message.outgoing, enabled: replying) { reply(message) })
                if !message.protectedContent && !message.reactions.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(message.reactions, id: \.self) { emoji in
                            let badge = Text("\(emoji) 1").font(.footnote).padding(6).background(.regularMaterial, in: Capsule())
                            Group {
                                if thread.canReact {
                                    Button { inbox.react(emoji, to: message.id, in: id) } label: { badge }
                                        .accessibilityLabel("Retirar reação \(emoji)")
                                } else {
                                    badge
                                }
                            }
                            .contextMenu { Button("Quem reagiu") { inspecting = message } }
                        }
                    }
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if !selected.isEmpty {
                if !selected.insert(message.id).inserted { selected.remove(message.id) }
            } else if searching {
                jump(message.id)
            } else if message.media != nil {
                if !voice.active { viewing = message }
            } else if let quote = item(message.quotedID) {
                jump(quote.id)
            }
        }
        .accessibilityAction(named: Text("Selecionar")) { select(message) }
    }

    private func canReply(_ message: DemoMessage) -> Bool {
        writable && !thread.isVault && !message.protectedContent && selected.isEmpty && !live && !preparingMedia
    }

    private var allowForward: Bool { !thread.isVault && !thread.isLocked && !thread.isArchived }

    private func reply(_ message: DemoMessage) {
        guard canReply(message) else { return }
        cancelContext()
        quoting = message.id
        endSearch()
        composing = true
    }

    private func select(_ message: DemoMessage) {
        composing = false
        live = false
        voice.pause()
        player.stop()
        expression = nil
        selected.insert(message.id)
    }

    @ViewBuilder private func actions(_ message: DemoMessage) -> some View {
        if selected.isEmpty {
            if !message.protectedContent {
                if thread.canReact {
                    Menu {
                        ForEach(DemoMessage.emoji, id: \.self) { emoji in
                            let added = message.reactions.contains(emoji)
                            Button(added ? "Retirar \(emoji)" : emoji) {
                                inbox.react(emoji, to: message.id, in: id)
                            }
                            .disabled(!added && message.reactions.count >= 3)
                        }
                    } label: { Label("Reagir", systemImage: "face.smiling") }
                }
                if canReply(message) {
                    Button { reply(message) } label: { Label("Responder", systemImage: "arrowshape.turn.up.left") }
                }
                Button {
                    if let current = item(message.id) {
                        UIPasteboard.general.setItems([["public.utf8-plain-text": current.text]], options: [.localOnly: true])
                    }
                } label: { Label("Copiar", systemImage: "doc.on.doc") }
                if writable && message.editable && !live && !preparingMedia {
                    Button {
                        cancelContext()
                        editing = message.id
                        editText = message.text
                        allowedHost = message.previewHost
                        for member in inbox.mentionCandidates(for: id) where message.mentionedIDs.contains(member.id) {
                            mentions[member.id] = mentionTag(member)
                        }
                        composing = true
                    } label: { Label("Editar", systemImage: "pencil") }
                }
                if allowForward {
                    Button { forwarding = [message.id] } label: {
                        Label("Reencaminhar", systemImage: "arrowshape.turn.up.right")
                    }
                }
            }
            Button { inspecting = message } label: { Label("Informação", systemImage: "info.circle") }
            Button(role: .destructive) { deleting = [message.id] } label: {
                Label("Apagar", systemImage: "trash")
            }
            Divider()
            Button { select(message) } label: { Label("Selecionar", systemImage: "checkmark.circle") }
        }
    }

    private var selectionBar: some View {
        HStack(spacing: 22) {
            Button("Cancelar") { selected.removeAll() }
            Spacer()
            Text("\(selected.count)").monospacedDigit()
            Spacer()
            Button { deleting = selected } label: { Image(systemName: "trash") }
                .accessibilityLabel("Apagar seleção")
            if allowForward {
                Button { forwarding = selected } label: { Image(systemName: "arrowshape.turn.up.right") }
                    .disabled(selected.contains { item($0) == nil })
                    .accessibilityLabel("Reencaminhar seleção")
            }
        }
        .padding()
        .background(.regularMaterial)
    }

    private func bubble(_ message: DemoMessage) -> some View {
        let fill = bubbleColor(outgoing: message.outgoing)
        return VStack(alignment: .leading, spacing: 5) {
            if !message.protectedContent {
                if message.forwarded {
                    Label("Reencaminhada", systemImage: "arrowshape.turn.up.right")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let quote = message.quotedID {
                    Text(item(quote)?.text ?? "Mensagem indisponível")
                        .font(.footnote).lineLimit(2)
                        .padding(.leading, 7)
                        .overlay(alignment: .leading) { Rectangle().fill(champagne).frame(width: 3) }
                }
                if let host = message.previewHost {
                    Label(host, systemImage: "link").font(.caption).foregroundStyle(.secondary)
                }
            }
            if !message.protectedContent, let asset = message.media?.asset {
                if asset.kind == .photo || asset.kind == .sticker {
                    SampleThumbnail(asset: asset).frame(width: 158, height: 110)
                } else {
                    Label(asset.label, systemImage: asset.symbol).font(.headline)
                    if asset.kind == .voice { Text("\(asset.duration) s · \(asset.mask)").font(.caption) }
                }
            }
            HStack(alignment: .bottom, spacing: 8) {
                Text(summary(message))
                    .fixedSize(horizontal: false, vertical: true)
                if !message.previousTexts.isEmpty {
                    Image(systemName: "pencil").font(.caption2).accessibilityLabel("Editada")
                }
                Text(message.time)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .fixedSize()
            }
        }
        .foregroundColor(palette.ink)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(fill, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .background(alignment: message.outgoing ? .bottomTrailing : .bottomLeading) {
            BubbleTip()
                .fill(fill)
                .frame(width: 16, height: 13)
                .scaleEffect(x: message.outgoing ? 1 : -1, y: 1)
                .offset(x: message.outgoing ? 5 : -5)
        }
        .padding(message.outgoing ? .leading : .trailing, 46)
        .frame(maxWidth: .infinity, alignment: message.outgoing ? .trailing : .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("message.bubble")
    }

    private func summary(_ message: DemoMessage) -> String {
        guard message.protectedContent else {
            if let media = message.media { return media.caption }
            return message.text
        }
        guard let media = message.media else { return "Conteúdo protegido" }
        switch media.status {
        case .viewed: return "Conteúdo já aberto"
        case .exhausted: return "Tentativas esgotadas"
        case .removed: return "Conteúdo destruído"
        case .available:
            if media.code != nil { return "Conteúdo protegido" }
            if media.policy == .hold { return "Manter premido para ver" }
            return media.asset?.kind == .voice ? "Ouvir uma vez" : "Ver uma vez"
        }
    }

    private func bubbleColor(outgoing: Bool) -> Color {
        switch (scheme == .dark, outgoing) {
        case (true, true): return Color(red: 48 / 255, green: 41 / 255, blue: 33 / 255)
        case (true, false): return Color(red: 38 / 255, green: 38 / 255, blue: 39 / 255)
        case (false, true): return Color(red: 241 / 255, green: 233 / 255, blue: 218 / 255)
        case (false, false): return Color(red: 245 / 255, green: 245 / 255, blue: 246 / 255)
        }
    }

    // Parse only. No WebKit, DNS resolution or preview request is made.
    private static func host(in text: String) -> String? {
        for token in text.split(whereSeparator: \.isWhitespace) {
            guard let url = URLComponents(string: String(token)),
                  let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
                  url.user == nil, url.password == nil, let host = url.host, !host.isEmpty else { continue }
            return host
        }
        return nil
    }

    private var candidates: [DemoThread] { inbox.mentionCandidates(for: id) }

    private func mentionTag(_ member: DemoThread) -> String {
        let duplicate = candidates.contains { $0.id != member.id && $0.name.hasPrefix(member.name) }
        return duplicate ? "@\(member.name) (\(member.id))" : "@\(member.name)"
    }

    private var mentionQuery: String? {
        guard thread.isGroup, let last = draft.split(whereSeparator: \.isWhitespace).last,
              last.first == "@", draft.hasSuffix(String(last)) else { return nil }
        return String(last.dropFirst())
    }

    @ViewBuilder private var composeContext: some View {
        if editing != nil || quoting != nil || live {
            HStack {
                Image(systemName: live ? "waveform" : editing != nil ? "pencil" : "arrowshape.turn.up.left")
                Text(live ? "Em direto · pré-visualização local" : item(editing ?? quoting)?.text ?? "Mensagem indisponível")
                    .lineLimit(1)
                Spacer()
                Button { cancelContext() } label: { Image(systemName: "xmark.circle.fill") }
                    .accessibilityLabel("Cancelar")
            }
            .font(.subheadline)
            .padding(10)
            .background(.regularMaterial)
        }
        if !preparingMedia, let term = mentionQuery {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(candidates.filter { term.isEmpty || $0.name.localizedStandardContains(term) }) { member in
                        Button {
                            let tag = mentionTag(member)
                            mentions[member.id] = tag
                            draft = String(draft.dropLast(term.count + 1)) + tag + " "
                        } label: {
                            Text(mentionTag(member)).padding(8).background(palette.surface, in: Capsule())
                        }
                        .accessibilityIdentifier("mention.\(member.id)")
                    }
                }
                .padding(6)
            }
            .background(.regularMaterial)
        }
        if !thread.isVault && !live && !preparingMedia, let host = Self.host(in: draft), host != declinedHost {
            HStack {
                Label(host, systemImage: "link").lineLimit(1)
                Spacer()
                if host != allowedHost {
                    Button("Prévia local") { allowedHost = host }
                } else {
                    Text("Sem acesso à rede").foregroundStyle(.secondary)
                }
                Button {
                    allowedHost = nil
                    declinedHost = host
                } label: { Image(systemName: "xmark.circle") }
                .accessibilityLabel("Recusar prévia")
            }
            .font(.footnote).padding(10).background(.regularMaterial)
        }
    }

    private func startCall(incoming: Bool) {
        guard allowsCalls && !voice.active else { return }
        player.stop()
        composing = false
        expression = nil
        self.incoming = incoming
        calling = true
    }

    private func moveToPrivateCaption() {
        guard privateCaption == nil, let i = inbox.threads.firstIndex(where: { $0.id == id }) else { return }
        privateCaption = inbox.threads[i].draft
        inbox.threads[i].draft = ""
        inbox.threads[i].draftMentions = [:]
        allowedHost = nil
        declinedHost = nil
    }

    private func clearMedia() {
        privateCaption = nil
        attachments = []
        expression = nil
        policy = .normal
        code = nil
        voice.discard()
        player.stop()
    }

    @ViewBuilder private func mediaPanel(_ value: MediaPanel) -> some View {
        switch value {
        case .code:
            ContentCodeSheet {
                moveToPrivateCaption()
                code = $0
                policy = .normal
                voice.once = false
                allowedHost = nil
            }
        case .share:
            DemoShare(inbox: $inbox)
        case .mask:
            DemoVoiceOptions(preset: $voice.preset, preview: voice.preview, player: player)
        case .files:
            MediaFiles(messages: messages)
        default:
            DemoPicker(panel: value) { assets in
                guard canAttach && writable else { staleAction = true; return }
                attachments = assets
                policy = assets.first?.kind == .photo && code == nil && !thread.isVault ? .once(save: false) : .normal
                if policy != .normal { moveToPrivateCaption() }
                expression = nil
            }
        }
    }

    private func useExpression(_ item: DemoAsset) -> Bool {
        guard canAttach, !preparingMedia, writable else { return false }
        if item.kind == .sound {
            guard allowsVoice else { return false }
            attachments = [item]
        } else {
            guard inbox.commitMedia([item], to: id, caption: "", quoting: quoting, protection: .normal,
                                    code: nil, consumeDraft: false) else { staleAction = true; return false }
            quoting = nil
            endSearch()
        }
        return true
    }

    private func expressionButton(_ kind: DemoAsset.Kind, _ symbol: String, _ label: String) -> some View {
        Button {
            composing = false
            player.stop()
            expression = expression == kind ? nil : kind
        } label: {
            Image(systemName: symbol).frame(width: 34, height: 44)
        }
        .accessibilityLabel(Text(label))
        .accessibilityIdentifier(kind == .sound ? "media.sounds" : "media.stickers")
        .accessibilityAddTraits(expression == kind ? .isSelected : [])
    }

    private var codeButton: some View {
        Button {
            if code != nil {
                // Only explicit removal of a text code may return it to the ordinary editor.
                code = nil
                if attachments.isEmpty, let caption = privateCaption {
                    privateCaption = nil
                    draft = caption
                }
            } else { panel = .code }
        } label: {
            Image(systemName: code == nil ? "lock" : "lock.fill").frame(width: 30, height: 44)
        }
        .accessibilityLabel(code == nil ? "Proteger com código" : "Remover código")
        .accessibilityIdentifier("media.lock")
    }

    private var accessoryMenu: some View {
        Menu {
            ForEach([MediaPanel.gallery, .camera, .video, .file]) { choice in
                Button(choice.title) { composing = false; expression = nil; panel = choice }
                    .accessibilityIdentifier("media.\(choice.rawValue)")
            }
            if quoting == nil && !thread.isVault && code == nil {
                Button("Proteger conteúdo com código") { expression = nil; panel = .code }
            }
        } label: {
            Image(systemName: "plus").font(.system(size: 22)).frame(width: 34, height: 44)
        }
        .accessibilityIdentifier("media.attach")
        .accessibilityLabel("Anexar")
    }

    private var voiceMaskButton: some View {
        Button { player.stop(); panel = .mask } label: {
            Image("xauxat-mask").renderingMode(.template).resizable().scaledToFit()
                .frame(width: 24, height: 24).frame(width: 34, height: 44)
        }
        .foregroundColor(voice.preset == .original ? .secondary : champagne)
        .accessibilityLabel("Efeitos de voz")
    }

    @ViewBuilder private var composer: some View {
        if let code {
            Label(code.limit.map { "Protegido · \($0) tentativas" } ?? "Protegido · sem limite", systemImage: "lock")
                .font(.caption).frame(maxWidth: .infinity).padding(.top, 5).background(.regularMaterial)
        }
        if voice.active {
            Text("Gravação de exemplo · sem microfone")
                .font(.caption).frame(maxWidth: .infinity).padding(.top, 6).background(.regularMaterial)
        }
        HStack(alignment: .bottom, spacing: 4) {
            if voice.preview {
                previewControls
            } else if voice.interaction.active {
                TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                    VoiceRecordingStatus(interaction: voice.interaction, time: voice.elapsed, levels: voice.levels(voice.elapsed),
                                         color: champagne, deleteRecording: { voice.discard() },
                                         listenOnce: code == nil && !thread.isVault ? $voice.once : nil)
                }.frame(height: 44)
            } else {
                if canAttach && attachments.isEmpty { accessoryMenu }
                if !thread.isVault && allowsVoice && draft.isEmpty && !preparingMedia && canAttach { voiceMaskButton }
                if canAttach && !thread.isVault && quoting == nil && (code != nil || !draft.isEmpty || !attachments.isEmpty) { codeButton }
                editor
                if canAttach && draft.isEmpty && attachments.isEmpty && code == nil {
                    Button { panel = .camera; expression = nil } label: {
                        Image(systemName: "camera").font(.system(size: 20)).frame(width: 34, height: 44)
                    }.accessibilityLabel("Câmara")
                }
            }
            if draft.isEmpty && attachments.isEmpty && allowsVoice && editing == nil && !live && !voice.preview {
                VoiceRecordingButton(interaction: voice.interaction, color: champagne, begin: { locked in
                    composing = false
                    player.stop()
                    expression = nil
                    voice.begin(locked)
                }, move: { voice.move($0, $1) }, release: { voice.release($0) }, cancelTouch: { _ in
                    if voice.interaction.phase == .holding { voice.discard() }
                }, pause: { voice.pause() })
            } else {
                Button(action: submit) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 35))
                        .frame(width: 44, height: 44)
                }
                .disabled(!voice.preview && attachments.isEmpty && draft.allSatisfy { $0.isWhitespace })
                .accessibilityLabel(thread.isVault ? "Guardar nota local" : "Simular envio")
                .accessibilityIdentifier("composer.send")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(.regularMaterial)
    }

    private var previewControls: some View {
        HStack(spacing: 4) {
            Button { clearMedia() } label: { Image(systemName: "trash") }
                .accessibilityLabel("Apagar gravação")
                .accessibilityIdentifier("voice.cancel")
            Button { player.play("Voz", mask: voice.preset.rawValue, speed: voice.speed) } label: {
                Image(systemName: "play.fill")
            }.accessibilityLabel("Ouvir amostra")
            VoiceRecordingWaveform(levels: voice.levels(voice.duration))
            Menu {
                ForEach([Float(0.5), 1, 1.5, 2], id: \.self) { speed in
                    Button(String(format: "%g×", speed)) { voice.speed = speed }
                }
            } label: { Text(String(format: "%g×", voice.speed)).font(.caption) }
            if !thread.isVault {
                voiceMaskButton
                if code == nil { VoiceListenOnceButton(selection: $voice.once, color: champagne) }
                if !voice.once && quoting == nil { codeButton }
            }
            Button { player.stop(); voice.resume() } label: { Image(systemName: "mic.fill") }
                .accessibilityLabel("Retomar gravação")
                .accessibilityIdentifier("voice.resume")
        }
        .frame(height: 44)
        .buttonStyle(.plain)
    }

    private var editor: some View {
        let outline = RoundedRectangle(cornerRadius: 21)
        return HStack(spacing: 0) {
            TextField(thread.isVault ? LocalizedStringKey("Nota") : "Mensagem", text: Binding(get: { draft }, set: { draft = $0 }))
                .focused($composing)
                .submitLabel(.send)
                .onSubmit(submit)
                .accessibilityIdentifier("composer")
                .padding(.leading, 12)
                .layoutPriority(1)
            if canAttach && !preparingMedia {
                if !thread.isVault && draft.isEmpty && allowsVoice {
                    expressionButton(.sound, "waveform", "Sons")
                }
                expressionButton(.sticker, "face.smiling", "Autocolantes")
            }
        }
        .padding(.trailing, 4)
        .frame(maxWidth: .infinity, minHeight: 44)
        .background(scheme == .dark ? palette.background : Color.white, in: outline)
        .overlay(outline.strokeBorder(Color.secondary.opacity(0.35), lineWidth: 0.5).allowsHitTesting(false))
    }

    private func cancelContext() {
        live = false
        if editing != nil {
            editText = ""
            editMentions.removeAll()
            allowedHost = nil
            declinedHost = nil
        }
        editing = nil
        quoting = nil
    }

    private func submit() {
        if preparingMedia {
            guard !voice.active || voice.preview else { return }
            let assets = voice.preview ? [voice.asset] : attachments
            let mode: DemoMedia.Policy = voice.preview ? (voice.once ? .once(save: false) : .normal) : policy
            guard inbox.commitMedia(assets, to: id, caption: draft, quoting: quoting, protection: mode,
                                    code: code, consumeDraft: true) else { staleAction = true; return }
            clearMedia()
            endSearch()
            cancelContext()
            allowedHost = nil
            declinedHost = nil
            return
        }
        guard !draft.allSatisfy({ $0.isWhitespace }) else { return }
        let ids = mentions.compactMap { key, tag -> String? in
            let tokens = draft.components(separatedBy: tag)
            guard tokens.count > 1 else { return nil }
            return (1..<tokens.count).contains { i in
                (tokens[i - 1].last?.isWhitespace ?? true) &&
                ((tokens[i].first.map { $0.isWhitespace || $0.isPunctuation }) ?? true)
            } ? key : nil
        }
        let preview = !live && !thread.isVault && Self.host(in: draft) == allowedHost ? allowedHost : nil
        let allowed = Set(inbox.mentionCandidates(for: id).map(\.id))
        guard ids.allSatisfy(allowed.contains) else { staleMention = true; return }
        guard inbox.commitText(draft, to: id, editing: editing, quoting: quoting, mentions: ids, preview: preview) else {
            staleAction = true
            return
        }
        endSearch()
        cancelContext()
        allowedHost = nil
        declinedHost = nil
    }
}

private struct BubbleTip: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: .zero)
        path.addLine(to: CGPoint(x: rect.midX + 2, y: 0))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.maxY),
                          control: CGPoint(x: rect.midX + 2, y: rect.maxY - 2))
        path.addQuadCurve(to: .zero, control: CGPoint(x: 0, y: rect.maxY))
        return path
    }
}
