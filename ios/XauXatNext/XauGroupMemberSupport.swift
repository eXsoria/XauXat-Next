// MemberSupportView and SecondaryChatView, XauXat 370.
// Copyright © 2025 SimpleX Chat. See ios/NOTICE.md and LICENSE.reference.
import SwiftUI

@MainActor
struct XauGroupMemberSupport: View {
    private typealias Topic = GroupResponse.SupportTopic
    private typealias Audience = GroupResponse.SupportAudience
    private enum Prompt: Equatable {
        case send(Audience, String)
        case delete(Topic)
    }

    @ObservedObject var groups: XauGroups
    @ObservedObject var profile: XauProfile
    let request: XauGroupReportSheet
    @Environment(\.scenePhase) private var scene
    @Environment(\.dismiss) private var dismiss
    @State private var topics: [Topic]?
    @State private var selected: String?
    @State private var chat: GroupResponse.SupportChat?
    @State private var prompt: Prompt?
    @State private var draft = ""
    @State private var query = ""
    @State private var issue: String?
    @State private var writing = false
    @State private var uncertain = false
    @State private var revision = UUID()

    private var scope: GroupResponse.ReportScope { request.scope }
    private var active: Bool { scene == .active && request.valid(groups, profile) }
    private var member: String? { scope.moderating ? selected : scope.member }
    private var topic: Topic? {
        topics?.first { $0.member == member && $0.matches(scope, members: groups.members) }
    }
    private var audience: Audience? {
        guard active, let topic else { return nil }
        return chat?.audience(scope, topic: topic, members: groups.members)
    }
    private var editable: Bool { active && !writing && !uncertain && !groups.busy }
    // MemberSupportView, eXsoria/XauXat 8d263036.
    @Environment(\.colorScheme) private var scheme
    @FocusState private var searchFocussed: Bool
    private var shown: [Topic] {
        let term = query.trimmingCharacters(in: .whitespaces)
        return (topics ?? []).filter {
            $0.matches(scope, members: groups.members) &&
            (term.isEmpty || $0.title.localizedCaseInsensitiveContains(term))
        }.sorted { a, b in
            if (a.unreadCount > 0) != (b.unreadCount > 0) { return a.unreadCount > 0 }
            return (a.date ?? .distantPast) > (b.date ?? .distantPast)
        }
    }

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                if active {
                    if let issue {
                        Text(verbatim: issue).foregroundStyle(.red).font(.footnote).padding(10)
                    }
                    if member == nil {
                        inbox
                    } else if let chat, let topic {
                        conversation(chat, topic: topic)
                    } else if issue == nil {
                        ProgressView()
                    }
                }
            }
            .navigationTitle(topic?.title ?? scope.supportTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if selected != nil {
                        Button("Voltar") { go(to: nil) }.disabled(writing)
                    } else {
                        Button("Fechar") { dismiss() }.disabled(writing)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button { Task { await load() } } label: { Image(systemName: "arrow.clockwise") }
                        .accessibilityLabel("Atualizar conversas")
                        .disabled(!editable)
                }
            }
            .alert("Confirmar ação", isPresented: Binding(
                get: { prompt != nil && active },
                set: { if !$0 { prompt = nil } }
            ), presenting: prompt) { item in
                switch item {
                case let .send(confirmed, text):
                    Button("Enviar") { send(text, confirmed: confirmed) }
                case let .delete(item):
                    Button("Apagar neste dispositivo", role: .destructive) { change(item, delete: true) }
                }
                Button("Cancelar", role: .cancel) {}
            } message: { item in
                switch item {
                case .send(let confirmed, _):
                    Text("Esta conversa é separada do grupo e dos contactos. Cada mensagem chega à moderação do grupo. Vão receber esta mensagem \(confirmed.names).")
                case .delete(let item):
                    Text("Apagar a tua cópia da conversa de apoio com \(item.title)? O membro e os outros moderadores mantêm as suas cópias.")
                }
            }
        }
        .navigationViewStyle(.stack)
        .privacySensitive()
        .interactiveDismissDisabled(writing)
        .task(id: member) {
            // Local reads only. The existing group worker owns the Tor route.
            while active && !Task.isCancelled {
                await load()
                do { try await Task.sleep(nanoseconds: 5_000_000_000) } catch { break }
            }
        }
        .onChange(of: active) { if !$0 { clear() } }
        .onDisappear(perform: clear)
    }

    private var inbox: some View {
        XauXatSettingsList {
            if topics == nil && issue == nil { ProgressView() }
            if let topics {
                if !topics.isEmpty {
                    xauMemberSearchField(text: $query, focussed: $searchFocussed, XauXatPalette(scheme).ink, .secondary)
                        .padding(.leading, 8)
                }
                if shown.isEmpty {
                    Text(query.isEmpty ? "Sem conversas com membros" : "Sem resultados")
                        .foregroundStyle(.secondary)
                }
                ForEach(shown) { item in
                    Button { go(to: item.member) } label: {
                        let member = groups.members.first { $0.id == item.member }
                        HStack {
                            Image(systemName: "person.crop.circle.fill")
                                .resizable().scaledToFit().frame(width: 38, height: 38)
                                .foregroundColor(.secondary).padding(.trailing, 2)
                            VStack(alignment: .leading) {
                                Text(verbatim: item.title).foregroundColor(XauXatPalette(scheme).ink)
                                    .lineLimit(1)
                                Text(verbatim: member?.status ?? member?.roleName ?? "")
                                    .lineLimit(1)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            if item.unreadCount > 0 {
                                Text("\(item.unreadCount)").font(.caption).foregroundColor(.white)
                                    .padding(.horizontal, 4)
                                    .frame(minWidth: 21, minHeight: 21)
                                    .background(Color.accentColor, in: Capsule())
                            }
                        }
                    }
                    .swipeActions(edge: .leading, allowsFullSwipe: true) {
                        if item.unreadCount > 0 {
                            Button { change(item, delete: false) } label: {
                                Label("Lida", systemImage: "checkmark")
                            }
                            .tint(.accentColor)
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        if !item.isMe {
                            Button { prompt = .delete(item) } label: {
                                Label("Apagar", systemImage: "trash")
                            }
                            .tint(.red)
                        }
                    }
                    .disabled(!editable)
                }
            }
        }
        .refreshable { await load() }
    }

    // SecondaryChatView uses the same bubbles and composer as ChatView (XauXat 8d263036).
    @FocusState private var composing: Bool

    private func conversation(_ content: GroupResponse.SupportChat, topic: Topic) -> some View {
        VStack(spacing: 0) {
            Label("Esta conversa fica separada do grupo, dos contactos e do apoio da Exsoria. Os moderadores veem as mensagens.",
                  systemImage: "person.2")
                .font(.footnote).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading).padding(12)
            Divider()
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(content.messages) { message in
                            bubble(message).id(message.id)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 12)
                }
                .onTapGesture { composing = false }
                .onAppear {
                    if let id = content.messages.last?.id { reader.scrollTo(id, anchor: .bottom) }
                }
                .onChange(of: content.messages.last?.id) { id in
                    if let id { withAnimation { reader.scrollTo(id, anchor: .bottom) } }
                }
            }
            if topic.unreadCount > 0 {
                Button("Marcar como lida") { change(topic, delete: false) }
                    .disabled(!editable).font(.footnote).padding(8)
            }
            Divider()
            composer
        }
    }

    private func bubble(_ message: GroupResponse.SupportMessage) -> some View {
        let meta = XauMessageMeta(status: message.status, edited: false,
                                  time: message.date?.formatted(date: .omitted, time: .shortened))
        return VStack(alignment: .leading, spacing: 4) {
            if !message.outgoing {
                Text(verbatim: message.name ?? "Membro").font(.caption).foregroundStyle(.secondary)
                    .lineLimit(2).padding(.leading, 48).padding(.top, 3)
            }
            HStack(alignment: .top, spacing: 10) {
                if !message.outgoing { XauXatAvatar(placement: .member, image: nil) }
                XauBubbleContent(meta: meta, overlaid: false, sticker: false) {
                    Text(verbatim: message.text).fixedSize(horizontal: false, vertical: true)
                }
                .modifier(XauBubbleFrame(outgoing: message.outgoing, sticker: false, bottom: 5))
                .environment(\.xauBubbleSent, message.bubbleSent)
                .modifier(XauBubbleRow(outgoing: message.outgoing))
            }
        }
    }

    @ViewBuilder private var composer: some View {
        if let audience, !uncertain {
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Destinatários").font(.caption.bold())
                    Text(verbatim: audience.names).font(.caption).lineLimit(3)
                }.padding(.horizontal, 12)
                XauConversationComposer(
                    draft: $draft, focus: $composing,
                    canSend: editable && GroupResponse.SupportMessage.accepts(draft),
                    submit: {
                        guard editable, self.audience == audience, GroupResponse.SupportMessage.accepts(draft) else { return }
                        prompt = .send(audience, draft)
                    },
                    unavailable: {},
                    textOnly: true
                )
                .disabled(writing)
                if draft.utf8.count > 4096 {
                    Text("Encurta a mensagem. O limite é de 4096 bytes.").font(.footnote).foregroundStyle(.red)
                }
            }
            .padding(.top, 8)
        } else if !uncertain {
            Text("De momento só podes ler esta conversa.").font(.footnote).foregroundStyle(.secondary).padding()
        }
    }

    private func go(to id: String?) {
        guard !writing else { return }
        revision = UUID()
        prompt = nil
        draft = ""
        chat = nil
        issue = nil
        uncertain = false
        selected = id
    }

    private func clear() {
        request.permit.revoke()
        revision = UUID()
        topics = nil
        chat = nil
        prompt = nil
        draft = ""
        query = ""
        issue = nil
    }

    private func load() async {
        guard editable, prompt == nil, !Task.isCancelled else { return }
        let ticket = UUID()
        revision = ticket
        do {
            let subjects = try await groups.supportTopics(in: scope, permit: request.permit)
            guard ticket == revision, active else { return }
            var content: GroupResponse.SupportChat?
            if let member {
                guard let target = subjects.first(where: { $0.member == member }) else { throw PairedFailure.refused }
                content = try await groups.supportChat(target, in: scope, permit: request.permit)
            }
            guard ticket == revision, active, !Task.isCancelled else { return }
            topics = subjects
            chat = content
            issue = nil
        } catch {
            guard ticket == revision, active, !Task.isCancelled else { return }
            topics = nil
            chat = nil
            issue = "Não foi possível consultar o apoio deste grupo."
        }
    }

    private func send(_ text: String, confirmed: Audience) {
        guard editable, let chat, let topic, confirmed == audience, text.utf8.elementsEqual(draft.utf8) else {
            issue = "Os destinatários mudaram. Atualiza a conversa antes de enviar."
            return
        }
        writing = true
        prompt = nil
        revision = UUID()
        Task { @MainActor in
            do {
                try await groups.sendSupport(text, to: confirmed, topic: topic, chat: chat, permit: request.permit)
                writing = false
                guard active else { return }
                draft = ""
                await load()
            } catch {
                writing = false
                guard active else { return }
                uncertain = error as? PairedFailure == .uncertain
                issue = uncertain ? "Envio por confirmar. Reabre a conversa para verificar antes de enviar outra vez."
                                  : "Não foi possível enviar. Atualiza a conversa e confirma os destinatários."
            }
        }
    }

    private func change(_ item: Topic, delete: Bool) {
        guard editable, topics?.contains(item) == true else { return }
        writing = true
        prompt = nil
        revision = UUID()
        Task { @MainActor in
            do {
                try await groups.updateSupport(item, in: scope, delete: delete, permit: request.permit)
                writing = false
                guard active else { return }
                await load()
            } catch {
                writing = false
                guard active else { return }
                issue = "A conversa pode ter mudado. Atualiza e tenta de novo."
            }
        }
    }
}
