// XauXat 8d263036 · Chat/ComposeMessage/SendMessageView.swift · AGPL-3.0
import SwiftUI

@MainActor
struct XauSharedVaultSheet: View {
    @ObservedObject var gate: XauVaultGate
    @ObservedObject var vaults: XauSharedVaults
    @ObservedObject var profile: XauProfile
    @ObservedObject var directory: XauConversations
    @ObservedObject var groups: XauGroups
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene

    private var active: Bool {
        scene == .active && gate.current(gate.request) && profile.slotID == gate.scope.owner
    }

    var body: some View {
        ZStack {
            if active {
                if gate.granted {
                    NavigationView {
                        SharedVaultNotes(gate: gate, vaults: vaults, profile: profile, directory: directory,
                                         groups: groups, finish: close)
                    }
                    .navigationViewStyle(.stack)
                    .task { await vaults.refresh(gate) }
                } else {
                    XauConversationLock(chat: gate, request: gate.request, sharedVault: true)
                }
            }
        }
        .privacySensitive()
        .onAppear { if !active { close() } }
        .onChange(of: active) { if !$0 { close() } }
        .onDisappear { vaults.close(gate) }
    }

    private func close() {
        vaults.close(gate)
        dismiss()
    }
}

@MainActor
private struct SharedVaultNotes: View {
    let gate: XauVaultGate
    @ObservedObject var vaults: XauSharedVaults
    @ObservedObject var profile: XauProfile
    @ObservedObject var directory: XauConversations
    @ObservedObject var groups: XauGroups
    let finish: () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var draft = ""
    @State private var issue: String?
    @State private var saving = false
    @State private var showingMembers = false
    @State private var confirmation: GroupResponse.Departure?
    @State private var visibleID: String?
    @State private var choosing = false
    @State private var picker: XauAttachmentPicker.Request?
    @State private var fileSheet: XauRoomFileSelection?
    @Namespace private var viewport

    private var room: SharedVault.Room? { vaults.room(gate.room) }
    private var palette: XauXatPalette { XauXatPalette(scheme) }
    private var active: Bool { gate.granted && gate.current(gate.request) && vaults.ready }
    private var waiting: Bool { saving || vaults.busy || !active }
    private var readTarget: String? {
        guard !showingMembers, !waiting, confirmation == nil, !choosing, picker == nil, fileSheet == nil,
              (room?.unreadCount ?? 0) > 0 else { return nil }
        return visibleID
    }

    var body: some View {
        VStack(spacing: 0) {
            if vaults.failed {
                Spacer()
                Button("Não foi possível ler o cofre. Tentar novamente") { Task { await vaults.refresh(gate) } }
                    .padding(22)
                Spacer()
            } else if active, let room {
                if !room.writable {
                    Text(verbatim: room.detail).font(.subheadline).padding(10)
                        .background(.regularMaterial, in: Capsule())
                }
                if vaults.rows.isEmpty {
                    Spacer()
                    Image(systemName: "lock.square.fill").font(.largeTitle).accessibilityHidden(true)
                    Text("Ainda não há notas.").font(.headline).padding(.top, 8)
                    Spacer()
                } else { notes }
                if let issue { Text(verbatim: issue).foregroundStyle(palette.danger).font(.footnote).padding(.horizontal) }
                if room.writable { composer }
                else if room.mayInvite || room.mayResume(vaults.members) {
                    XauXatPrimaryButton(label: "Adicionar membros", enabled: !waiting) { showingMembers = true }
                        .padding(.horizontal, 22).padding(.bottom, 12)
                }
            } else { ProgressView() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ConversationWallpaper(scheme: scheme))
        .navigationTitle(room?.title ?? "Cofre partilhado")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Fechar", action: finish) }
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button("Membros do cofre") { showingMembers = true }
                    if let target = vaults.departure {
                        Button(target.action == .close ? "Encerrar cofre" : "Sair do cofre", role: .destructive) {
                            confirmation = target
                        }
                    }
                } label: { Image(systemName: "ellipsis.circle") }
                .disabled(waiting || vaults.failed)
                .accessibilityLabel("Opções do cofre")
            }
        }
        .sheet(isPresented: $showingMembers) {
            SharedVaultMembers(gate: gate, vaults: vaults, directory: directory, groups: groups)
        }
        .confirmationDialog("Cofre partilhado", isPresented: Binding(
            get: { confirmation != nil && confirmation == vaults.departure }, set: { if !$0 { confirmation = nil } }
        ), titleVisibility: .visible, presenting: confirmation) { target in
            Button(target.action == .close ? "Encerrar para todos" : "Sair do cofre", role: .destructive) {
                leave(target)
            }
            Button("Cancelar", role: .cancel) {}
        } message: { target in
            if target.action == .close {
                Text("Encerrar este cofre para todos os membros? As cópias que já receberam podem continuar nos seus dispositivos.")
            } else { Text("Deixar de receber novas notas deste cofre? Os outros membros mantêm as suas cópias.") }
        }
        .disabled(picker != nil)
        .overlay {
            if let picker {
                XauAttachmentPicker(source: picker.source, multiple: true) { files in
                    guard self.picker?.id == picker.id else { return }
                    self.picker = nil
                    guard !files.isEmpty, !waiting, room?.writable == true, groups.filesEnabled else { return }
                    showFile(.send(files))
                }
                .id(picker.id)
            }
        }
        .sheet(item: $fileSheet) { item in
            XauRoomFileSheet(store: vaults, selection: item, recipient: room?.title ?? "Cofre partilhado",
                             transfers: groups.files.transfers, gallery: gallery(item), current: { current(item) },
                             upload: { file, caption in
                guard current(item), case .send = item.action else { throw PairedFailure.closed }
                do {
                    try await vaults.sendFile(file, caption: caption, gate: gate, profile: profile)
                } catch {
                    if active, (error as? PairedFailure) == .uncertain {
                        issue = attachmentIssue(error, sending: true)
                    }
                    throw error
                }
            }, download: { row in
                guard current(item), case let .open(source) = item.action,
                      source.sameRevision(as: row), let target = vaults.source(source, gate: gate)
                else { throw PairedFailure.closed }
                return try await vaults.openFile(target, gate: gate)
            })
        }
        .onDisappear {
            draft = ""
            confirmation = nil
            issue = nil
            picker = nil
            fileSheet = nil
        }
    }

    // eXsoria/XauXat 8d263036, Chat/ChatItem/FullScreenMediaView.swift
    // (Evgeny, SimpleX Chat 2022). AGPL-3.0, see ios/NOTICE.md.
    private func gallery(_ item: XauRoomFileSelection) -> XauRoomGallery? {
        guard case .open = item.action else { return nil }
        return XauRoomGallery(rows: { vaults.rows }, permits: { row in
            guard current(item) else { return false }
            // fileRow revalidates the live grant even during an active transfer.
            let source = SharedVault.FileSource(account: item.owner, room: gate.room,
                                               session: item.session, row: row)
            return vaults.fileRow(source, gate: gate) != nil
        }, fetch: { row in
            guard current(item), let source = vaults.source(row, gate: gate) else { throw PairedFailure.closed }
            return try await vaults.openFile(source, gate: gate)
        })
    }

    private func showFile(_ action: XauRoomFileSelection.Action) {
        guard !waiting, !vaults.failed, fileSheet == nil else { return }
        guard groups.filesEnabled else {
            issue = "As transferências de ficheiros estão indisponíveis nesta versão."
            return
        }
        issue = nil
        fileSheet = XauRoomFileSelection(owner: gate.scope.owner, room: .vault(gate.room),
                                         session: gate.id, action: action)
    }

    private func current(_ item: XauRoomFileSelection) -> Bool {
        guard active, !vaults.failed, fileSheet?.id == item.id, item.owner == profile.slotID,
              item.session == gate.id, item.room == .vault(gate.room), groups.filesEnabled else { return false }
        switch item.action {
        case .send: return room?.writable == true
        case .open(let row):
            let source = SharedVault.FileSource(account: item.owner, room: gate.room, session: item.session, row: row)
            return vaults.fileRow(source, gate: gate) != nil
        }
    }

    private var notes: some View {
        GeometryReader { bounds in
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(vaults.rows) { row in
                            VStack(alignment: .leading, spacing: 4) {
                                if !row.outgoing {
                                    Text(verbatim: row.name ?? "Membro").font(.subheadline.weight(.semibold))
                                        .foregroundStyle(palette.selectedTab).lineLimit(1)
                                }
                                if row.hidden { Text("Nota indisponível").italic() }
                                else if row.attachment != nil {
                                    XauRoomFileBubble(row: row, enabled: groups.filesEnabled &&
                                                      room?.phase.canReadFiles == true) { showFile(.open(row)) }
                                        .disabled(waiting)
                                }
                                else if let value = row.normalText { Text(verbatim: value) }
                                else { Text("Conteúdo protegido").italic() }
                                HStack(spacing: 4) {
                                    if let date = row.date { Text(date, style: .time) }
                                    if let status = row.status { Text(verbatim: status) }
                                }.font(.caption2).foregroundStyle(.secondary)
                            }
                            .modifier(ChatBubbleFace(outgoing: row.outgoing))
                            .environment(\.xauBubbleSent, row.bubbleSent)
                            .padding(row.outgoing ? .leading : .trailing, 46)
                            .frame(maxWidth: .infinity, alignment: row.outgoing ? .trailing : .leading)
                            .id(row.id)
                            .background(GeometryReader { proxy in
                                let bottom = proxy.frame(in: .named(viewport)).maxY
                                Color.clear.preference(key: GroupReadEdge.self,
                                    value: GroupReadEdge.value(row.id, bottom: bottom, height: bounds.size.height))
                            })
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                }
                .coordinateSpace(name: viewport)
                .onPreferenceChange(GroupReadEdge.self) { visibleID = $0?.id }
                .onAppear { if let id = vaults.rows.last?.id { reader.scrollTo(id, anchor: .bottom) } }
                .onChange(of: vaults.rows.last?.id) { id in
                    if let id { reader.scrollTo(id, anchor: .bottom) }
                }
            }
        }
        .task(id: readTarget) {
            guard let target = readTarget else { return }
            do { try await Task.sleep(nanoseconds: 160_000_000) } catch { return }
            guard target == readTarget else { return }
            await vaults.markVisible(target, gate: gate)
        }
    }

    private var composer: some View {
        HStack(spacing: 6) {
            Button {
                if groups.filesEnabled { choosing = true }
                else { issue = "As transferências de ficheiros estão indisponíveis nesta versão." }
            } label: {
                Image(systemName: "plus").font(.title2.weight(.medium)).frame(width: 32, height: 44)
            }
            .accessibilityLabel("Adicionar ficheiro")
            .accessibilityIdentifier("vault.shared.addFile")
            .disabled(waiting)
            .confirmationDialog("Adicionar ao cofre", isPresented: $choosing, titleVisibility: .visible) {
                Button("Tirar fotografia") { picker = .init(source: .camera) }
                Button("Escolher da fototeca") { picker = .init(source: .library) }
                Button("Escolher vídeo") { picker = .init(source: .video) }
                Button("Colar imagem") { picker = .init(source: .paste) }
                Button("Escolher ficheiro") { picker = .init(source: .document) }
                Button("Cancelar", role: .cancel) {}
            }
            NativeTextEditor(text: $draft, blocksInput: false)
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(scheme == .dark ? palette.background : Color.white, in: RoundedRectangle(cornerRadius: 21))
                .overlay(RoundedRectangle(cornerRadius: 21).strokeBorder(Color.secondary.opacity(0.35), lineWidth: 0.5).allowsHitTesting(false))
                .accessibilityLabel("Nota")
                .accessibilityIdentifier("vault.shared.note")
            Button(action: save) {
                Image(systemName: "arrow.up.circle.fill").resizable().frame(width: 29, height: 29).frame(width: 44, height: 44)
            }
            .disabled(waiting || !SharedVault.valid(draft))
            .accessibilityLabel("Partilhar nota")
            .accessibilityIdentifier("vault.shared.saveNote")
        }
        .padding(.horizontal, 12).padding(.vertical, 4)
        .background(.regularMaterial)
    }

    private func save() {
        guard !waiting, room?.writable == true, SharedVault.valid(draft) else { return }
        let value = draft
        issue = nil
        saving = true
        Task {
            defer { saving = false }
            do {
                try await vaults.post(value, profile: profile, gate: gate)
                if active, draft.utf8.elementsEqual(value.utf8) { draft = "" }
            } catch {
                guard active else { return }
                if (error as? PairedFailure) == .uncertain && draft.utf8.elementsEqual(value.utf8) { draft = "" }
                issue = sharedVaultIssue(error)
            }
        }
    }

    private func leave(_ target: GroupResponse.Departure) {
        guard !waiting, target == vaults.departure else { return }
        saving = true
        Task {
            defer { saving = false }
            do { try await vaults.leave(target, gate: gate); finish() }
            catch { if active { issue = sharedVaultIssue(error) } }
        }
    }
}
