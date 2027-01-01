// XauXat 8d263036 · Chat/ComposeMessage/SendMessageView.swift · AGPL-3.0
import SwiftUI

@MainActor
struct VaultTimeline: View {
    typealias Note = PersonalVault.Note
    @Binding var session: PersonalVault.Session?
    @ObservedObject var profile: XauProfile
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var phase
    @State private var draft = ""
    @State private var editing: Note?
    @State private var pending: [Note] = []
    @State private var selection: Set<UUID>?
    @State private var saving = false
    @State private var issue: String?
    @State private var choosing = false
    @State private var picker: XauAttachmentPicker.Request?
    @State private var fileSheet: VaultFileRequest?
    private var palette: XauXatPalette { XauXatPalette(scheme) }
    private var notes: [Note] { session?.document.notes ?? [] }

    var body: some View {
        VStack(spacing: 0) {
            if let selection {
                HStack {
                    Button("Cancelar") { self.selection = nil }
                    Spacer()
                    Button("Selecionar tudo") { self.selection = Set(notes.map(\.id)) }
                    Spacer()
                    Button(role: .destructive) {
                        pending = notes.filter { selection.contains($0.id) }
                    } label: { Label("Apagar (\(selection.count))", systemImage: "trash").labelStyle(.iconOnly) }
                        .disabled(selection.isEmpty)
                }
                .padding()
            }
            if notes.isEmpty {
                Spacer()
                Image(systemName: "lock.square.fill").font(.largeTitle).accessibilityHidden(true)
                Text("Ainda não tens notas.").font(.headline).padding(.top, 8)
                Spacer()
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .trailing, spacing: 8) {
                            ForEach(notes) { note in
                                bubble(note).id(note.id)
                            }
                        }
                        .padding(.horizontal, 16).padding(.vertical, 12)
                    }
                    .onAppear { if let id = notes.last?.id { proxy.scrollTo(id, anchor: .bottom) } }
                    .onChange(of: notes.last?.id) { id in
                        if let id { withAnimation { proxy.scrollTo(id, anchor: .bottom) } }
                    }
                }
            }
            if let issue {
                Text(verbatim: issue).font(.footnote).foregroundStyle(palette.danger).padding(.horizontal)
            }
            if selection == nil { composer }
        }
        .background(ConversationWallpaper(scheme: scheme))
        .foregroundStyle(palette.ink)
        .disabled(saving || picker != nil)
        .overlay {
            if let picker {
                XauAttachmentPicker(source: picker.source) { item in
                    guard self.picker?.id == picker.id else { return }
                    self.picker = nil
                    if let item { show(.add(item)) }
                }
                .id(picker.id)
            }
        }
        .sheet(item: $fileSheet) { item in
            VaultFileSheet(request: item, session: $session, profile: profile)
        }
        .alert("Apagar conteúdo?", isPresented: Binding(
            get: { !pending.isEmpty }, set: { if !$0 { pending = [] } }
        ), presenting: pending) { targets in
            Button("Apagar (\(targets.count))", role: .destructive) { change(.delete(targets)) }
            Button("Cancelar", role: .cancel) {}
        } message: { _ in
            Text("As notas e os ficheiros selecionados serão apagados definitivamente deste cofre.")
        }
        .onDisappear {
            picker = nil
            fileSheet = nil
            choosing = false
            draft = ""
            editing = nil
            pending = []
            selection = nil
        }
    }

    private func bubble(_ note: Note) -> some View {
        HStack(spacing: 8) {
            if let selection {
                Image(systemName: selection.contains(note.id) ? "checkmark.circle.fill" : "circle")
            }
            Spacer(minLength: 28)
            VStack(alignment: .trailing, spacing: 5) {
                if let file = note.attachment {
                    HStack(spacing: 10) {
                        Image(systemName: file.image ? "photo.fill" : "doc.fill").font(.title2)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: file.image ? "Fotografia" : file.name)
                                .lineLimit(2).truncationMode(.middle)
                            Text(verbatim: xauFileSize(UInt64(file.size))).font(.caption).foregroundStyle(palette.muted)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.footnote)
                    }
                }
                if !note.text.isEmpty {
                    Text(verbatim: note.text).frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack(spacing: 5) {
                    if note.edited { Text("Editada") }
                    Text(note.date, style: .date)
                    Text(note.date, style: .time)
                }.font(.caption2).foregroundStyle(palette.muted)
            }
            .modifier(ChatBubbleFace(outgoing: true, bottom: 5))
        }
        .contentShape(Rectangle())
        .onTapGesture {
            guard var selected = selection else {
                if note.attachment != nil { show(.open(note)) }
                return
            }
            if !selected.insert(note.id).inserted { selected.remove(note.id) }
            selection = selected
        }
        .contextMenu {
            if selection == nil {
                if note.attachment != nil {
                    Button { show(.open(note)) } label: { Label("Abrir", systemImage: "doc") }
                }
                Button { editing = note; draft = note.text; issue = nil } label: {
                    Label("Editar", systemImage: "pencil")
                }.disabled(!draft.isEmpty || editing != nil)
                Button { selection = [note.id] } label: {
                    Label("Selecionar mais", systemImage: "checkmark.circle")
                }
                Button(role: .destructive) { pending = [note] } label: {
                    Label("Apagar", systemImage: "trash")
                }
            }
        }
    }

    private var composer: some View {
        VStack(spacing: 8) {
            if editing != nil {
                HStack {
                    Label("Editar nota", systemImage: "pencil")
                    Spacer()
                    Button("Cancelar") { editing = nil; draft = ""; issue = nil }
                }.font(.subheadline)
            }
            HStack(alignment: .bottom, spacing: 10) {
                Button { choosing = true } label: {
                    Image(systemName: "plus").font(.title2.weight(.medium)).frame(width: 32, height: 44)
                }
                .accessibilityLabel("Adicionar ficheiro")
                .accessibilityIdentifier("vault.attach")
                .disabled(editing != nil)
                .confirmationDialog("Adicionar ao cofre", isPresented: $choosing, titleVisibility: .visible) {
                    Button("Tirar fotografia") { picker = .init(source: .camera) }
                    Button("Escolher da fototeca") { picker = .init(source: .library) }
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
                    .accessibilityIdentifier("vault.note")
                Button { change(.save(editing, draft)) } label: {
                    Image(systemName: editing == nil ? "arrow.up.circle.fill" : "checkmark.circle.fill")
                        .resizable().frame(width: 29, height: 29).frame(width: 44, height: 44)
                }
                .disabled(!Note.accepts(draft) && !(draft.isEmpty && editing?.attachment != nil))
                .accessibilityIdentifier("vault.saveNote")
                .accessibilityLabel("Guardar nota")
            }
        }.padding(.horizontal, 12).padding(.vertical, 4)
        .background(.regularMaterial)
    }

    private func show(_ action: VaultFileRequest.Action) {
        guard !saving, phase == .active, let session, fileSheet == nil,
              session.scope.owner == profile.slotID, (try? session.scope.check()) != nil else { return }
        fileSheet = VaultFileRequest(action: action, vault: session.header.id, version: session.document.version,
                                     view: session.scope.view)
    }

    private func change(_ update: PersonalVault.Mutation) {
        guard !saving, phase == .active, let current = session,
              current.scope.owner == profile.slotID else { return }
        saving = true
        issue = nil
        Task { @MainActor in
            defer { saving = false }
            do {
                let saved = try await VaultStore.shared.mutate(current, update)
                try saved.scope.check()
                guard current.scope.owner == profile.slotID, phase == .active else { return }
                session = saved
                switch update {
                case .save:
                    editing = nil
                    draft = ""
                case let .delete(targets):
                    selection = nil
                    if let editing, targets.contains(editing) { self.editing = nil; draft = "" }
                }
            } catch {
                issue = (error as? PersonalVault.Failure)?.message ?? PersonalVault.Failure.unavailable.message
            }
        }
    }
}
