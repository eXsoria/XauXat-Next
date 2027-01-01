// UI from eXsoria/XauXat 8d263036, Chat/ChatItem/FullScreenMediaView.swift (Evgeny, SimpleX Chat 2022). AGPL-3.0, see ios/NOTICE.md.
import SwiftUI
import UniformTypeIdentifiers

struct XauAttachmentSelection: Identifiable {
    enum Action {
        case send(XauPickedAttachment)
        case batch([XauPickedAttachment])
        case open(XauHistory.Message.RowID)
        case protectedFile(ConversationCodeFile, owner: UUID)
    }

    let id = UUID()
    let route: UUID
    let bookmark: ConversationBookmark
    let action: Action
    var reply: UUID? = nil
    var requiresCode = false
}

@MainActor
struct XauAttachmentSheet: View {
    @ObservedObject var chat: PairedConversation
    let selection: XauAttachmentSelection
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @State private var caption = ""
    @State private var loading = false
    @State private var batchTask: Task<Void, Never>?
    @State private var problem: String?
    @State private var mode: XauSingleMode?
    @State private var showingPlus = false
    @ObservedObject private var plus = XauXatPlusEntitlements.shared
    @State private var allowSave = false
    @State private var protecting = false
    @State private var setup: XauProtectedFileDraft?
    @State private var sentProtected = false
    @State private var page: XauHistory.Message.RowID?
    @State private var previous = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var usesCode: Bool { selection.requiresCode || protecting }

    private var live: PairedSnapshot? {
        guard scene == .active, chat.bookmark === selection.bookmark else { return nil }
        return chat.messages(for: selection.route)
    }

    var body: some View {
        if case let .protectedFile(source, owner) = selection.action {
            XauProtectedFilePresentation(chat: chat, selection: selection, source: source, owner: owner)
                .id(selection.id)
        } else {
            ordinarySheet
        }
    }

    private var ordinarySheet: some View {
        NavigationView {
            Group {
                if let live {
                    switch selection.action {
                    case .protectedFile:
                        unavailable
                    case let .send(file):
                        if live.phase == .active { confirmation(file, recipient: live.contactName) }
                        else { unavailable }
                    case let .batch(files):
                        if live.phase == .active, selection.reply == nil {
                            XauMultipleAttachments(chat: chat, selection: selection, recipient: live.contactName,
                                                   files: files, task: $batchTask)
                                .id(selection.id)
                        } else { unavailable }
                    case let .open(original):
                        let id = page ?? original
                        if let file = chat.fileInfo(id, for: selection.route, in: selection.bookmark) {
                            if page != nil && !XauMediaGallery.contains(id, in: live.rows) {
                                unavailable
                            } else if let single = file.single, !id.outgoing, !file.cancelled {
                                XauSinglePreview(chat: chat, route: selection.route, bookmark: selection.bookmark,
                                                 row: id, mode: single, file: file)
                            } else if file.largeDocument, file.available, live.phase == .active {
                                XauReceivedDocument(file: file, transfers: chat.transfers) { saving in
                                    try await chat.readDocument(id, for: selection.route, in: selection.bookmark,
                                                                saving: saving)
                                }.id(id)
                            } else if file.available, !file.largeDocument {
                                XauReceivedFile(file: file, transfers: chat.transfers, sticker: sticker(id, file),
                                                onPage: paging(from: id)) {
                                    try await chat.readFile(id, for: selection.route, in: selection.bookmark)
                                }
                                .id(id)
                                .transition(.asymmetric(insertion: .move(edge: previous ? .leading : .trailing),
                                                        removal: .move(edge: previous ? .trailing : .leading)))
                            } else { unavailable }
                        } else { unavailable }
                    }
                } else { unavailable }
            }
            .navigationTitle("Anexo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if let batchTask {
                        // Stop the series even if the current file is already committing.
                        Button("Parar envio", role: .destructive) { batchTask.cancel() }
                            .accessibilityIdentifier("attachment.cancelTransfer")
                    } else {
                        Button("Fechar") { dismiss() }.disabled(loading)
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
        .sheet(item: $setup, onDismiss: { if sentProtected { dismiss() } }) { draft in
            XauCodeSetup(payload: draft.payload, current: {
                scene == .active && !sentProtected && setup?.id == draft.id &&
                chat.codeFileOwner(for: selection.route, in: selection.bookmark) == draft.owner &&
                selection.reply == nil && chat.replySession == nil
            }, send: { envelope, permit in
                guard setup?.id == draft.id, !sentProtected, usesCode, envelope.kind == draft.payload.kind else {
                    throw PairedFailure.closed
                }
                try await chat.uploadCodeFile(envelope, for: selection.route, in: selection.bookmark,
                                              owner: draft.owner, permit: permit)
                sentProtected = true
                setup = nil
            })
            .overlay(alignment: .bottom) {
                XauTransferStatus(transfers: chat.transfers)
            }
        }
        .interactiveDismissDisabled(loading || batchTask != nil)
        .onDisappear { batchTask?.cancel() }
        .privacySensitive()
    }

    private func paging(from id: XauHistory.Message.RowID) -> ((Bool) -> Void)? {
        guard let rows = live?.rows, XauMediaGallery.contains(id, in: rows) else { return nil }
        return { back in
            guard !chat.busy, let current = live,
                  let next = XauMediaGallery.adjacent(to: id, previous: back, in: current.rows),
                  chat.fileInfo(next, for: selection.route, in: selection.bookmark)?.available == true
            else { return }
            previous = back
            withAnimation(reduceMotion ? nil : .easeIn(duration: 0.2)) { page = next }
        }
    }

    private func sticker(_ id: XauHistory.Message.RowID, _ file: ConversationAttachment) -> XauStickerAccess? {
        guard let scope = chat.expressions(for: selection.route),
              let row = live?.rows.first(where: { $0.rowID == id }),
              row.attachment == file, file.sticker(caption: row.text) else { return nil }
        return XauStickerAccess(scope: scope) {
            chat.expressions(for: selection.route) === scope &&
            chat.fileInfo(id, for: selection.route, in: selection.bookmark) == file &&
            live?.rows.first(where: { $0.rowID == id })?.text == row.text
        }
    }

    private var unavailable: some View {
        Text("Este anexo já não está disponível.").foregroundStyle(.secondary)
    }

    private func confirmation(_ file: XauPickedAttachment, recipient: String) -> some View {
        ScrollView {
            VStack(spacing: 18) {
                Text("Enviar a \(recipient)").font(.headline)
                if let reply = selection.reply {
                    if chat.replySession == reply, let preview = chat.replyPreview {
                        Label { Text(verbatim: preview).lineLimit(3) } icon: {
                            Image(systemName: "arrowshape.turn.up.left")
                        }
                        .font(.subheadline)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("attachment.quote")
                    } else {
                        Text("A mensagem mudou. Escolhe novamente.").foregroundStyle(.secondary)
                    }
                }
                XauSendingFilePreview(file: file)
                if selection.reply == nil && !selection.requiresCode {
                    Toggle(isOn: $protecting) {
                        Label("Proteger com código", systemImage: "lock.fill")
                    }
                    .accessibilityIdentifier("attachment.protected")
                    .disabled(loading || file.largeDocument != nil)
                    if file.largeDocument != nil {
                        Text("A proteção com código está disponível em documentos até 8 MB.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if file.kind == "image" && selection.reply == nil {
                    if usesCode {
                        Text("O destinatário só pode ver esta fotografia uma vez, depois de introduzir o código.")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else { photoOptions.disabled(loading) }
                }
                XauMetadataWarning(hasVideo: file.kind == "video", hasDocument: file.kind == "file")
                TextField("Adicionar legenda", text: $caption)
                    .textFieldStyle(.roundedBorder).disabled(loading)
                if !ConversationAttachment.validCaption(caption) {
                    Text("Escolhe uma legenda mais curta, sem conteúdo protegido.").font(.footnote)
                }
                if let problem { Text(verbatim: problem).foregroundStyle(.red).font(.footnote) }
                if loading {
                    XauTransferStatus(transfers: chat.transfers, pending: "A enviar…")
                } else {
                    XauXatPrimaryButton(label: usesCode ? "Definir código" : "Enviar",
                                         enabled: !sentProtected && chat.canAttach && selection.reply == chat.replySession &&
                                         ConversationAttachment.validCaption(caption)) {
                        guard !loading, !sentProtected, live?.phase == .active, selection.reply == chat.replySession else { return }
                        if usesCode {
                            guard selection.reply == nil, setup == nil,
                                  let owner = chat.codeFileOwner(for: selection.route, in: selection.bookmark) else { return }
                            problem = nil
                            do {
                                setup = XauProtectedFileDraft(owner: owner, payload: try file.protectedPayload(caption: caption))
                            } catch { problem = "Este anexo não pode ser protegido." }
                            return
                        }
                        loading = true
                        problem = nil
                        let text = caption
                        var selected = file
                        if file.kind == "image" {
                            selected.single = mode
                            selected.allowSave = mode == .viewOnce && allowSave
                        }
                        let confirmed = selected
                        Task { @MainActor in
                            defer { loading = false }
                            do {
                                try await chat.upload(confirmed, caption: text, for: selection.route,
                                                      in: selection.bookmark, replyingTo: selection.reply)
                                dismiss()
                            } catch { problem = attachmentIssue(error, sending: true) }
                        }
                    }
                    .accessibilityIdentifier("attachment.confirm")
                }
            }.padding(22)
        }
    }

    @ViewBuilder private var photoOptions: some View {
        // XauXat 0.0.1 8d263036 · Chat/ComposeMessage/ComposeImageView.swift · AGPLv3.
        // JRoberts, copyright © 2022 SimpleX Chat.
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                Text("Modo de fotografia")
                    .font(.subheadline.weight(.medium))
                Spacer(minLength: 8)
                Menu {
                    ForEach([nil, .viewOnce, .pressToView] as [XauSingleMode?], id: \.self) { candidate in
                        Button {
                            select(candidate)
                        } label: {
                            if candidate == .pressToView && !plus.isAuthorized(for: .pressToPreview) {
                                Label("Manter premido para ver · Plus", systemImage: "lock.fill")
                            } else {
                                Label(candidate?.label ?? "Normal", systemImage: candidate == mode ? "checkmark" : (candidate?.icon ?? "photo"))
                            }
                        }
                    }
                } label: {
                    Label(mode?.label ?? "Normal", systemImage: mode?.icon ?? "photo")
                        .font(.subheadline.weight(.semibold))
                }
            }

            if mode == .viewOnce {
                Toggle("Permitir guardar", isOn: $allowSave)
                    .font(.subheadline)
            }
        }
        .foregroundColor(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .sheet(isPresented: $showingPlus) {
            NavigationView {
                XauXatPlusView(plus: plus)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Fechar") { showingPlus = false }
                        }
                    }
            }
            .navigationViewStyle(.stack)
        }
        if mode != nil {
            Text("Usa esta opção com contactos que tenham o XauXat atualizado. Outros clientes podem não abrir a fotografia ou não respeitar o limite. A legenda fica na conversa.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func select(_ candidate: XauSingleMode?) {
        if candidate == .pressToView && !plus.isAuthorized(for: .pressToPreview) {
            showingPlus = true
            return
        }
        mode = candidate
        if mode != .viewOnce { allowSave = false }
    }
}

struct XauSendingFilePreview: View {
    let file: XauPickedAttachment

    var body: some View {
        if file.kind == "image" {
            XauAttachmentImage(data: file.data, pixels: 1440)
                .frame(maxHeight: 360).clipShape(RoundedRectangle(cornerRadius: 16))
        } else if file.kind == "voice", let seconds = file.duration {
            XauVoicePlayer(data: file.data, seconds: seconds, speeds: false)
        } else if file.kind == "video" {
            XauMoviePlayer(data: file.data)
                .frame(height: 300).clipShape(RoundedRectangle(cornerRadius: 16))
        } else {
            Image(systemName: "doc.fill").font(.system(size: 60)).foregroundStyle(.secondary)
            Text(verbatim: file.name).lineLimit(3).truncationMode(.middle)
        }
        Text(verbatim: xauFileSize(UInt64(file.byteCount))).foregroundStyle(.secondary)
    }
}

struct XauMetadataWarning: View {
    let hasVideo: Bool
    let hasDocument: Bool

    var body: some View {
        if hasVideo {
            Text("Os vídeos podem incluir metadados, como a localização.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        if hasDocument {
            Text("Os documentos serão enviados com o nome e os metadados originais.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}

func attachmentIssue(_ error: Error, sending: Bool) -> String {
    if error is CancellationError { return sending ? "Envio cancelado." : "Transferência cancelada." }
    switch error as? PairedFailure {
    case .network, .blocked: return "Não foi possível ligar ao servidor de ficheiros pelo Tor. Tenta novamente."
    case .full: return "Não há espaço disponível para este anexo."
    case .uncertain: return "Volta a abrir a conversa e verifica o histórico antes de repetir."
    default: return sending ? "Não foi possível enviar o anexo. Verifica o ficheiro e a legenda."
                            : "Não foi possível obter o anexo. Pode já não estar disponível."
    }
}

// Inspect only the active conversation's local descriptions. A swipe requests
// one ordinary file through the same authorisation path as an explicit tap.
enum XauMediaGallery {
    typealias Row = XauHistory.Message

    private static func eligible(_ row: Row) -> Bool {
        guard !row.markedDeleted, row.timed == nil, !Row.protectedContent(row.text),
              let file = row.attachment, file.available, !file.sticker(caption: row.text)
        else { return false }
        return file.kind == "image" || file.kind == "video"
    }

    static func contains(_ id: Row.RowID, in rows: [Row]) -> Bool {
        rows.first { $0.rowID == id }.map(eligible) == true
    }

    static func adjacent(to id: Row.RowID, previous: Bool, in rows: [Row]) -> Row.RowID? {
        guard let index = rows.firstIndex(where: { $0.rowID == id }), eligible(rows[index]) else { return nil }
        if previous { return rows[..<index].last(where: eligible)?.rowID }
        return rows[(index + 1)...].first(where: eligible)?.rowID
    }
}

// FullScreenMediaView.swift · Evgeny, copyright © 2022 SimpleX Chat.
// XauXat 0.0.1 8d263036. Never prefetch neighbouring files.
struct XauReceivedFile: View {
    @Environment(\.dismiss) private var dismiss
    @State private var zoomed = false
    let file: ConversationAttachment
    let transfers: XauFileTransfers
    var sticker: XauStickerAccess? = nil
    var onPage: ((Bool) -> Void)? = nil
    let fetch: () async throws -> Data
    @State private var data: Data?
    @State private var problem: String?
    @State private var retry = UUID()
    @State private var exporting = false

    var body: some View {
        Group {
            if let data, file.kind == "image" || file.kind == "video", sticker == nil {
                mediaView(data)
            } else {
                fileDetails
            }
        }
        .task(id: retry) {
            guard data == nil else { return }
            problem = nil
            do {
                let result = try await fetch()
                if !Task.isCancelled { data = result }
            } catch { if !Task.isCancelled { problem = attachmentIssue(error, sending: false) } }
        }
        .fileExporter(isPresented: $exporting, document: data.map { XauAttachmentExport(bytes: $0) },
                      contentType: .data, defaultFilename: file.name) { result in
            if case .failure = result { problem = "Não foi possível guardar o ficheiro." }
        }
    }

    private func mediaView(_ bytes: Data) -> some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if file.kind == "video" {
                // Keep the system playback controls clear of the viewer actions.
                XauMoviePlayer(data: bytes)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.top, 52)
            } else {
                XauZoomableScrollView(zoomed: $zoomed) {
                    ZStack {
                        Color.black
                        XauAttachmentImage(data: bytes, pixels: 2560)
                            .foregroundStyle(.white)
                    }
                    .onTapGesture { if !exporting { dismiss() } }
                }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .overlay(alignment: .topLeading) {
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .padding(.top, 8)
            .padding(.leading, 8)
            .accessibilityLabel("Fechar")
        }
        .overlay(alignment: .topTrailing) {
            Button { exporting = true } label: {
                Label("Guardar", systemImage: "square.and.arrow.down")
                    .font(.body.weight(.semibold))
                    .foregroundColor(.white)
            }
            .padding(.top, 18)
            .padding(.trailing, 18)
            .accessibilityLabel("Guardar em Ficheiros")
        }
        .overlay(alignment: .bottom) {
            if let problem {
                Text(verbatim: problem).font(.footnote).foregroundStyle(.white)
                    .padding().background(.black.opacity(0.7))
            }
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 80)
                .onEnded { gesture in
                    let t = gesture.translation
                    guard !zoomed, !exporting else { return }
                    let width = abs(t.width)
                    if t.height > 60 && t.height > width * 2 {
                        dismiss()
                    } else if width > 60 && width > abs(t.height) * 2 {
                        onPage?(t.width > 0)
                    }
                }
        )
        .accessibilityActions {
            if let onPage, !zoomed, !exporting {
                Button("Anterior") { onPage(true) }
                Button("Seguinte") { onPage(false) }
            }
        }
    }

    private var fileDetails: some View {
        VStack(spacing: 16) {
            if let data, file.kind == "image" {
                XauAttachmentImage(data: data, pixels: 2560)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let data, file.kind == "voice", let seconds = file.duration {
                XauVoicePlayer(data: data, seconds: seconds)
            } else {
                Image(systemName: "doc.fill").font(.system(size: 60)).foregroundStyle(.secondary)
            }
            if let sticker, let data {
                XauFavoriteStickerButton(data: data, access: sticker)
                    .id(sticker.scope.session)
            } else {
                Text(verbatim: file.name).font(.headline).lineLimit(3).truncationMode(.middle)
            }
            Text(verbatim: xauFileSize(file.size)).foregroundStyle(.secondary)
            if let problem { Text(verbatim: problem).font(.footnote).foregroundStyle(.red) }
            if data != nil {
                Button { exporting = true } label: {
                    Label("Guardar em Ficheiros", systemImage: "square.and.arrow.up")
                }.buttonStyle(.bordered)
            } else if problem != nil {
                Button("Tentar novamente") { retry = UUID() }
            } else {
                XauTransferStatus(transfers: transfers, pending: "A abrir…")
            }
        }
        .padding(22)
    }
}

//
//  ZoomableScrollView.swift
//  SimpleX
//
//  Created by Evgeny on 13/05/2022.
//  Copyright © 2022 SimpleX Chat. All rights reserved.
//

// XauXat 0.0.1 8d263036 · adapted for the authorised attachment only.

private struct XauZoomableScrollView<Content: View>: UIViewRepresentable {
    private var content: Content
    @Binding private var zoomed: Bool

    init(zoomed: Binding<Bool>, @ViewBuilder content: () -> Content) {
        _zoomed = zoomed
        self.content = content()
    }

    func makeUIView(context: Context) -> UIScrollView {
        // set up the UIScrollView
        let scrollView = UIScrollView()
        scrollView.delegate = context.coordinator  // for viewForZooming(in:)
        scrollView.maximumZoomScale = 20
        scrollView.minimumZoomScale = 1
        scrollView.bouncesZoom = true
        scrollView.backgroundColor = .black
        scrollView.insetsLayoutMarginsFromSafeArea = false

        // create a UIHostingController to hold our SwiftUI content
        let hostedView = context.coordinator.hostingController.view!
        hostedView.translatesAutoresizingMaskIntoConstraints = true
        hostedView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        hostedView.frame = scrollView.bounds
        scrollView.addSubview(hostedView)

        return scrollView
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(hostingController: UIHostingController(rootView: self.content), zoomed: $zoomed)
    }

    func updateUIView(_ uiView: UIScrollView, context: Context) {
        // update the hosting controller's SwiftUI content
        context.coordinator.hostingController.rootView = self.content
        assert(context.coordinator.hostingController.view.superview == uiView)
    }

    // MARK: - Coordinator
    @MainActor final class Coordinator: NSObject, UIScrollViewDelegate {
        @Binding private var zoomed: Bool
        var hostingController: UIHostingController<Content>

        init(hostingController: UIHostingController<Content>, zoomed: Binding<Bool>) {
            _zoomed = zoomed
            self.hostingController = hostingController
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            let isZoomed = scrollView.zoomScale > scrollView.minimumZoomScale
            if isZoomed != zoomed { zoomed = isZoomed }
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            hostingController.view
        }
    }
}

// Only the explicit export action hands verified bytes to the system.
struct XauAttachmentExport: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }
    let bytes: Data
    init(bytes: Data) { self.bytes = bytes }
    init(configuration: ReadConfiguration) throws { throw CocoaError(.fileReadUnknown) }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: bytes)
    }
}
