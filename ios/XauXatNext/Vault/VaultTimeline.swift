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
    @State private var unavailable = false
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
                        if let id { proxy.scrollTo(id, anchor: .bottom) }
                    }
                }
            }
            if let issue {
                Text(verbatim: issue).font(.footnote).foregroundStyle(palette.danger).padding(.horizontal)
            }
            if selection == nil { composer }
        }
        .foregroundStyle(palette.ink)
        .disabled(saving)
        .alert("Apagar notas?", isPresented: Binding(
            get: { !pending.isEmpty }, set: { if !$0 { pending = [] } }
        ), presenting: pending) { targets in
            Button("Apagar (\(targets.count))", role: .destructive) { change(.delete(targets)) }
            Button("Cancelar", role: .cancel) {}
        } message: { _ in
            Text("As notas selecionadas serão apagadas definitivamente deste cofre.")
        }
        .xauUnavailable($unavailable)
        .onDisappear {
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
                Text(verbatim: note.text).frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 5) {
                    if note.edited { Text("Editada") }
                    Text(note.date, style: .date)
                    Text(note.date, style: .time)
                }.font(.caption2).foregroundStyle(palette.muted)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .contentShape(Rectangle())
        .onTapGesture {
            guard var selected = selection else { return }
            if !selected.insert(note.id).inserted { selected.remove(note.id) }
            selection = selected
        }
        .contextMenu {
            if selection == nil {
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
                Button { unavailable = true } label: {
                    Image(systemName: "plus").frame(width: 40, height: 44)
                }.accessibilityLabel("Adicionar ficheiro")
                Group {
                    if #available(iOS 16, *) {
                        TextField("Nota", text: $draft, axis: .vertical).lineLimit(1...7)
                    } else {
                        TextField("Nota", text: $draft)
                    }
                }
                .autocorrectionDisabled()
                .accessibilityIdentifier("vault.note")
                .padding(.horizontal, 14).padding(.vertical, 11)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                Button { change(.save(editing, draft)) } label: {
                    Image(systemName: editing == nil ? "arrow.up.circle.fill" : "checkmark.circle.fill")
                        .font(.system(size: 34)).frame(width: 44, height: 44)
                }
                .disabled(!Note.accepts(draft))
                .accessibilityIdentifier("vault.saveNote")
                .accessibilityLabel("Guardar nota")
            }
        }.padding(.horizontal, 12).padding(.vertical, 8)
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
