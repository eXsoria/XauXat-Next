import SwiftUI

@MainActor
struct XauMultipleAttachments: View {
    @ObservedObject var chat: PairedConversation
    let selection: XauAttachmentSelection
    let recipient: String
    let files: [XauPickedAttachment]
    @Binding var task: Task<Void, Never>?

    var body: some View {
        XauAttachmentBatchView(recipient: recipient, files: files, task: $task, transfers: chat.transfers,
                           direct: true, current: {
            chat.bookmark === selection.bookmark &&
            chat.messages(for: selection.route)?.phase == .active && chat.canAttach &&
            chat.replySession == nil && selection.reply == nil
        }) { file, caption in
            try await chat.upload(file, caption: caption, for: selection.route,
                                  in: selection.bookmark, replyingTo: nil)
        }
    }
}

@MainActor
struct XauAttachmentBatchView: View {
    private let recipient: String
    private let transfers: XauFileTransfers
    private let direct: Bool
    private let current: () -> Bool
    private let upload: (XauPickedAttachment, String) async throws -> Void
    @Binding private var task: Task<Void, Never>?
    @State private var queue: XauAttachmentQueue
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene

    init(recipient: String, files: [XauPickedAttachment], task: Binding<Task<Void, Never>?>,
         transfers: XauFileTransfers, direct: Bool, current: @escaping () -> Bool,
         upload: @escaping (XauPickedAttachment, String) async throws -> Void) {
        self.recipient = recipient
        self.transfers = transfers
        self.direct = direct
        self.current = current
        self.upload = upload
        _task = task
        _queue = State(initialValue: XauAttachmentQueue(files))
    }

    private var canSend: Bool {
        scene == .active && current()
    }

    private var invalid: Int? {
        queue.pending.firstIndex {
            if $0.file.largeDocument != nil {
                return !direct || !ConversationAttachment.validLargeDocument($0.file, caption: $0.caption)
            }
            return $0.file.single != nil || (try? ConversationAttachment.upload($0.file, caption: $0.caption)) == nil
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Text("Enviar a \(recipient)").font(.headline)
                if let current = queue.current, let index = queue.pending.firstIndex(where: { $0.id == current.id }) {
                    if queue.total > 1 { strip(current) }
                    HStack {
                        Text("Anexo \(queue.committed + index + 1) de \(queue.total)").font(.subheadline)
                        Spacer()
                        if queue.phase == .editing {
                            Button(role: .destructive) {
                                queue.remove(current.id)
                                problem = nil
                                if queue.pending.isEmpty { dismiss() }
                            } label: { Label("Remover", systemImage: "trash") }
                        }
                    }
                    XauSendingFilePreview(file: current.file).id(current.id)
                    caption(Binding(
                        get: { queue.pending.first(where: { $0.id == current.id })?.caption ?? "" },
                        set: { queue.setCaption($0, for: current.id) }
                    ))
                    .id("caption-\(current.id)")
                    .textFieldStyle(.roundedBorder)
                    .disabled(queue.phase != .editing)
                    .accessibilityIdentifier("attachment.caption")
                }
            }
            .padding(22)
        }
        .safeAreaInset(edge: .bottom) {
            controls.padding(.horizontal, 22).padding(.vertical, 12).background(.regularMaterial)
        }
        .onDisappear { task?.cancel() }
    }

    @ViewBuilder
    private func caption(_ text: Binding<String>) -> some View {
        if #available(iOS 16, *) {
            TextField("Adicionar legenda", text: text, axis: .vertical).lineLimit(1...4)
        } else {
            TextField("Adicionar legenda", text: text)
        }
    }

    private func strip(_ current: XauAttachmentQueue.Item) -> some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(queue.pending.enumerated()), id: \.element.id) { index, item in
                        let number = queue.committed + index + 1
                        Button { queue.select(item.id) } label: {
                            VStack(spacing: 3) {
                                thumbnail(item.file).frame(width: 72, height: 56)
                                Text("\(number)").font(.caption.monospacedDigit())
                            }
                            .padding(3)
                            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10))
                            .overlay {
                                if current.id == item.id {
                                    RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor, lineWidth: 2)
                                }
                            }
                        }
                        .id(item.id)
                        .buttonStyle(.plain)
                        .accessibilityLabel("Anexo \(number), \(item.file.name)")
                        .accessibilityAddTraits(current.id == item.id ? .isSelected : [])
                    }
                }
            }
            .disabled(queue.phase != .editing)
            .onAppear { reader.scrollTo(current.id, anchor: .center) }
            .onChange(of: current.id) { reader.scrollTo($0, anchor: .center) }
        }
    }

    @ViewBuilder private func thumbnail(_ file: XauPickedAttachment) -> some View {
        if let data = ConversationAttachment.previewBytes(file.preview) {
            XauAttachmentImage(data: data, pixels: 160)
                .overlay {
                    if file.kind == "video" {
                        Image(systemName: "play.circle.fill").foregroundStyle(.white).shadow(radius: 2)
                    }
                }
        } else {
            Label { Text(verbatim: file.name).lineLimit(2).truncationMode(.middle) } icon: {
                Image(systemName: "doc.fill")
            }.font(.caption)
        }
    }

    private var controls: some View {
        VStack(spacing: 10) {
            if queue.pending.isEmpty {
                EmptyView()
            } else if queue.phase == .uncertain {
                Text("Não foi possível confirmar o anexo \(queue.committed + 1). Verifica o histórico antes de repetir.")
                    .foregroundStyle(.red)
            } else {
                if queue.committed > 0 {
                    Text("\(queue.committed) de \(queue.total) na fila de envio · \(queue.pending.count) por enviar")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if queue.phase == .sending {
                    Text("A enviar \(queue.committed + 1) de \(queue.total)…").font(.subheadline)
                    XauTransferStatus(transfers: transfers, pending: "A preparar…", showsCancel: false)
                } else {
                    XauMetadataWarning(hasVideo: queue.pending.contains { $0.file.kind == "video" },
                                       hasDocument: queue.pending.contains { $0.file.kind == "file" })
                    if let problem {
                        Text(verbatim: problem).font(.footnote).foregroundStyle(.red)
                    }
                    let invalid = self.invalid
                    if let invalid {
                        Text("Revê o anexo \(queue.committed + invalid + 1) e a respetiva legenda.").font(.footnote)
                    }
                    if direct, queue.pending.contains(where: { $0.file.kind == "image" }) {
                        Text("Para enviar uma fotografia de abertura única, escolhe só essa fotografia.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    XauXatPrimaryButton(label: queue.pending.count == 1 ? "Enviar 1 anexo" : "Enviar \(queue.pending.count) anexos",
                                        enabled: canSend && invalid == nil && !queue.pending.isEmpty, action: send)
                        .accessibilityIdentifier("attachment.confirm")
                }
            }
        }
    }

    private func send() {
        guard task == nil, canSend, invalid == nil, queue.begin() else { return }
        problem = nil
        task = Task { @MainActor in
            defer { task = nil }
            do {
                while let item = queue.pending.first {
                    try Task.checkCancellation()
                    guard canSend else { throw PairedFailure.closed }
                    try await upload(item.file, item.caption)
                    // This is a local commit. The user may have tapped Stop while
                    // the engine was sealing it. Never offer this item again.
                    guard queue.acknowledge(item.id) else { throw PairedFailure.uncertain }
                }
                dismiss()
            } catch {
                let uncertain = (error as? PairedFailure) == .uncertain
                queue.stop(uncertain: uncertain)
                let reason = attachmentIssue(error, sending: true)
                problem = "Anexo \(queue.committed + 1) de \(queue.total). \(reason)"
            }
        }
    }
}
