import SwiftUI
import UniformTypeIdentifiers

struct VaultFileRequest: Identifiable {
    enum Action {
        case add(XauPickedAttachment)
        case open(PersonalVault.Note)
    }

    let id = UUID()
    let action: Action
    let vault: UUID
    let version: UUID
    let view: ProfilePermit

    func matches(_ session: PersonalVault.Session) -> Bool {
        session.header.id == vault && session.document.version == version &&
            session.scope.view === view && (try? session.scope.check()) != nil
    }
}

@MainActor
struct VaultFileSheet: View {
    let request: VaultFileRequest
    @Binding var session: PersonalVault.Session?
    @ObservedObject var profile: XauProfile
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var bytes: Data?
    @State private var caption = ""
    @State private var issue: String?
    @State private var saving = false
    @State private var exporting = false
    @State private var confirmExport = false

    private var current: PersonalVault.Session? {
        guard phase == .active, let session, session.scope.owner == profile.slotID,
              request.matches(session) else { return nil }
        return session
    }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 18) {
                    if let current {
                        switch request.action {
                        case .add(let file):
                            preview(file.name, image: file.kind == "image", data: file.data)
                            TextField("Adicionar legenda", text: $caption)
                                .textFieldStyle(.roundedBorder)
                                .disabled(saving)
                            XauXatPrimaryButton(label: "Guardar no cofre", enabled: !saving &&
                                (caption.isEmpty || PersonalVault.Note.accepts(caption))) { save(file) }
                                .accessibilityIdentifier("vault.saveFile")
                            if saving { ProgressView() }
                        case .open(let note):
                            if let file = note.attachment, let bytes {
                                preview(file.name, image: file.image, data: bytes)
                                if !note.text.isEmpty { Text(verbatim: note.text) }
                                exportButton(file, data: bytes, scope: current.scope)
                            } else if issue == nil {
                                ProgressView("A abrir…")
                            }
                        }
                        if let issue { Text(verbatim: issue).foregroundStyle(.red).font(.footnote) }
                    }
                }.padding(22)
            }
            .navigationTitle(Text(verbatim: current?.header.title ?? ""))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fechar") { dismiss() }.disabled(saving)
                }
            }
        }
        .navigationViewStyle(.stack)
        .privacySensitive()
        .interactiveDismissDisabled(saving)
        .task {
            guard case .open(let note) = request.action, let current else { return }
            do {
                let result = try await VaultStore.shared.readFile(current, note: note)
                guard self.current != nil, !Task.isCancelled else { return }
                bytes = result
            } catch {
                if self.current != nil { issue = "Não foi possível abrir o ficheiro." }
            }
        }
        .onChange(of: phase) { if $0 != .active { clear() } }
        .onChange(of: profile.slotID) { _ in clear() }
        .onDisappear(perform: clear)
    }

    @ViewBuilder private func preview(_ name: String, image: Bool, data: Data) -> some View {
        if image {
            XauAttachmentImage(data: data, pixels: 2048)
                .frame(maxHeight: 420)
                .clipShape(RoundedRectangle(cornerRadius: 16))
        } else {
            Image(systemName: "doc.fill").font(.system(size: 60)).foregroundStyle(.secondary)
            Text(verbatim: name).font(.headline).lineLimit(4).truncationMode(.middle)
        }
        Text(verbatim: xauFileSize(UInt64(data.count))).foregroundStyle(.secondary)
    }

    private func exportButton(_ file: PersonalVault.Attachment, data: Data,
                              scope: PersonalVault.Scope) -> some View {
        Button { confirmExport = true } label: {
            Label("Guardar em Ficheiros", systemImage: "square.and.arrow.up")
        }
        .buttonStyle(.bordered)
        .alert("Guardar uma cópia fora do cofre?", isPresented: $confirmExport) {
            Button("Guardar") { if current != nil { exporting = true } }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("A cópia fica acessível sem o PIN do cofre e pode ser sincronizada pelo destino.")
        }
        .fileExporter(isPresented: $exporting, document: Export(bytes: data, scope: scope),
                      contentType: .data, defaultFilename: file.name) { result in
            if case .failure = result, current != nil { issue = "Não foi possível exportar o ficheiro." }
        }
    }

    private struct Export: FileDocument {
        static var readableContentTypes: [UTType] { [.data] }
        let bytes: Data
        let scope: PersonalVault.Scope
        init(bytes: Data, scope: PersonalVault.Scope) {
            self.bytes = bytes
            self.scope = scope
        }
        init(configuration: ReadConfiguration) throws { throw CocoaError(.fileReadUnknown) }
        func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
            try scope.check()
            return FileWrapper(regularFileWithContents: bytes)
        }
    }

    private func clear() {
        bytes = nil
        caption = ""
        exporting = false
        confirmExport = false
        issue = nil
    }

    private func save(_ file: XauPickedAttachment) {
        guard let current, !saving else { return }
        saving = true
        issue = nil
        let value = caption
        Task { @MainActor in
            defer { saving = false }
            do {
                let saved = try await VaultStore.shared.addFile(current, picked: file, caption: value)
                guard self.current != nil else { return }
                session = saved
                dismiss()
            } catch {
                if self.current != nil {
                    issue = (error as? PersonalVault.Failure)?.message ?? PersonalVault.Failure.unavailable.message
                }
            }
        }
    }
}
