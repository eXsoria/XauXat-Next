import SwiftUI
import UniformTypeIdentifiers

struct XauAttachmentSelection: Identifiable {
    enum Action {
        case send(XauPickedAttachment)
        case open(XauHistory.Message.RowID)
    }

    let id = UUID()
    let route: UUID
    let bookmark: ConversationBookmark
    let action: Action
}

@MainActor
struct XauAttachmentSheet: View {
    @ObservedObject var chat: PairedConversation
    let selection: XauAttachmentSelection
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @State private var caption = ""
    @State private var loading = false
    @State private var problem: String?

    private var live: PairedSnapshot? {
        guard scene == .active, chat.bookmark === selection.bookmark else { return nil }
        return chat.messages(for: selection.route)
    }

    var body: some View {
        NavigationView {
            Group {
                if let live {
                    switch selection.action {
                    case let .send(file):
                        if live.phase == .active { confirmation(file, recipient: live.contactName) }
                        else { unavailable }
                    case let .open(id):
                        if let file = chat.fileInfo(id, for: selection.route, in: selection.bookmark), file.available {
                            XauReceivedFile(file: file) {
                                try await chat.readFile(id, for: selection.route, in: selection.bookmark)
                            }
                        } else { unavailable }
                    }
                } else { unavailable }
            }
            .navigationTitle("Anexo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fechar") { dismiss() }.disabled(loading)
                }
            }
        }
        .navigationViewStyle(.stack)
        .interactiveDismissDisabled(loading)
        .privacySensitive()
    }

    private var unavailable: some View {
        Text("Este anexo já não está disponível.").foregroundStyle(.secondary)
    }

    private func confirmation(_ file: XauPickedAttachment, recipient: String) -> some View {
        ScrollView {
            VStack(spacing: 18) {
                Text("Enviar a \(recipient)").font(.headline)
                if file.kind == "image" {
                    XauAttachmentImage(data: file.data, pixels: 1440)
                        .frame(maxHeight: 360).clipShape(RoundedRectangle(cornerRadius: 16))
                } else if file.kind == "video" {
                    XauMoviePlayer(data: file.data)
                        .frame(height: 300).clipShape(RoundedRectangle(cornerRadius: 16))
                    Text("O vídeo pode incluir metadados, como a localização.")
                        .font(.footnote).foregroundStyle(.secondary)
                } else {
                    Image(systemName: "doc.fill").font(.system(size: 60)).foregroundStyle(.secondary)
                    Text(verbatim: file.name).lineLimit(3).truncationMode(.middle)
                    Text("O documento será enviado com o nome e os metadados originais.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Text(verbatim: xauFileSize(UInt64(file.data.count))).foregroundStyle(.secondary)
                TextField("Adicionar legenda", text: $caption)
                    .textFieldStyle(.roundedBorder).disabled(loading)
                if !ConversationAttachment.validCaption(caption) {
                    Text("Escolhe uma legenda mais curta, sem conteúdo protegido.").font(.footnote)
                }
                if let problem { Text(verbatim: problem).foregroundStyle(.red).font(.footnote) }
                if loading {
                    ProgressView("A enviar…")
                } else {
                    XauXatPrimaryButton(label: "Enviar", enabled: chat.canAttach &&
                                         ConversationAttachment.validCaption(caption)) {
                        guard !loading, live?.phase == .active else { return }
                        loading = true
                        problem = nil
                        let text = caption
                        Task { @MainActor in
                            defer { loading = false }
                            do {
                                try await chat.upload(file, caption: text, for: selection.route, in: selection.bookmark)
                                dismiss()
                            } catch { problem = attachmentIssue(error, sending: true) }
                        }
                    }
                    .accessibilityIdentifier("attachment.confirm")
                }
            }.padding(22)
        }
    }
}

private func attachmentIssue(_ error: Error, sending: Bool) -> String {
    switch error as? PairedFailure {
    case .network, .blocked: return "Não foi possível ligar ao servidor de ficheiros pelo Tor. Tenta novamente."
    case .full: return "Não há espaço disponível para este anexo."
    case .uncertain: return "Volta a abrir a conversa e verifica o histórico antes de repetir."
    default: return sending ? "Não foi possível enviar o anexo. Verifica o ficheiro e a legenda."
                            : "Não foi possível obter o anexo. Pode já não estar disponível."
    }
}

private struct XauReceivedFile: View {
    let file: ConversationAttachment
    let fetch: () async throws -> Data
    @State private var data: Data?
    @State private var problem: String?
    @State private var retry = UUID()
    @State private var exporting = false

    var body: some View {
        VStack(spacing: 16) {
            if let data, file.kind == "image" {
                XauAttachmentImage(data: data, pixels: 2560)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let data, file.kind == "voice", let seconds = file.duration {
                XauVoicePlayer(data: data, seconds: seconds)
            } else if let data, file.kind == "video" {
                XauMoviePlayer(data: data)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Image(systemName: "doc.fill").font(.system(size: 60)).foregroundStyle(.secondary)
            }
            Text(verbatim: file.name).font(.headline).lineLimit(3).truncationMode(.middle)
            Text(verbatim: xauFileSize(file.size)).foregroundStyle(.secondary)
            if let problem { Text(verbatim: problem).font(.footnote).foregroundStyle(.red) }
            if data != nil {
                Button { exporting = true } label: {
                    Label("Guardar em Ficheiros", systemImage: "square.and.arrow.up")
                }.buttonStyle(.bordered)
            } else if problem != nil {
                Button("Tentar novamente") { retry = UUID() }
            } else {
                ProgressView("A abrir…")
            }
        }
        .padding(22)
        .task(id: retry) {
            guard data == nil else { return }
            problem = nil
            do {
                let result = try await fetch()
                if !Task.isCancelled { data = result }
            } catch { if !Task.isCancelled { problem = attachmentIssue(error, sending: false) } }
        }
        .fileExporter(isPresented: $exporting, document: data.map { Export(bytes: $0) },
                      contentType: .data, defaultFilename: file.name) { result in
            if case .failure = result { problem = "Não foi possível guardar o ficheiro." }
        }
    }

    // Only the explicit export action hands verified bytes to the system.
    private struct Export: FileDocument {
        static var readableContentTypes: [UTType] { [.data] }
        let bytes: Data
        init(bytes: Data) { self.bytes = bytes }
        init(configuration: ReadConfiguration) throws { throw CocoaError(.fileReadUnknown) }
        func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
            FileWrapper(regularFileWithContents: bytes)
        }
    }
}
