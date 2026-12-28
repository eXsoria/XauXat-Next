import SwiftUI
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

extension ConversationAttachment {
    func inlineSticker(caption: String) -> Bool {
        sticker(caption: caption) && Self.previewBytes(preview)?.isEmpty == false
    }
}

func xauFileSize(_ size: UInt64) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(clamping: size), countStyle: .file)
}

/// Bound both source dimensions and decoded pixels before showing media.
struct XauAttachmentImage: View {
    let data: Data
    let pixels: Int
    @State private var bitmap: CGImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let bitmap {
                Image(decorative: bitmap, scale: 1).resizable().scaledToFit()
            } else if failed {
                Label("Sem pré-visualização", systemImage: "photo").font(.footnote)
            } else {
                ProgressView()
            }
        }
        .task(id: data) {
            bitmap = nil
            failed = false
            let result = await Task.detached(priority: .userInitiated) { [data, pixels] in
                Self.decode(data, pixels: pixels)
            }.value
            guard !Task.isCancelled else { return }
            bitmap = result
            failed = result == nil
        }
    }

    nonisolated static func decode(_ data: Data, pixels: Int) -> CGImage? {
        guard !data.isEmpty, data.count <= XauPickedAttachment.maxBytes,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source),
              [UTType.jpeg.identifier, UTType.png.identifier, UTType.gif.identifier].contains(type as String),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...16_384).contains(width), (1...16_384).contains(height),
              width * height <= 64_000_000 else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary)
    }
}

struct XauInlineMedia {
    let sticker: XauStickerAccess?
    let fetch: @MainActor () async throws -> Data
}

struct XauFileBubble: View {
    let file: ConversationAttachment
    let id: XauHistory.Message.RowID
    let caption: String
    @Environment(\.messageActions) private var actions

    var body: some View {
        XauFileButton(file: file, caption: caption, outgoing: id.outgoing, canOpen: canOpen,
                      media: actions?.inlineMedia?(id, file, caption)) { actions?.openAttachment?(id) }
            .disabled(actions?.openAttachment == nil)
    }

    private var canOpen: Bool {
        if file.codeKind != nil { return file.ready && !file.cancelled && (file.open_count ?? 0) == 0 }
        return file.canPresent(id)
    }
}

struct XauRoomFileBubble: View {
    let row: GroupResponse.Row
    let enabled: Bool
    var media: XauInlineMedia? = nil
    let open: () -> Void

    var body: some View {
        if enabled, let file = row.file {
            XauFileButton(file: file, caption: row.text, outgoing: row.outgoing, canOpen: file.available, media: media, open: open)
            if !row.text.isEmpty, row.text != file.name { XauMessageLinks(text: row.text, allowsLinks: false) }
        } else {
            Label("Anexo indisponível", systemImage: "doc").foregroundStyle(.secondary)
        }
    }
}

private struct XauFileButton: View {
    let file: ConversationAttachment
    let caption: String
    let outgoing: Bool
    let canOpen: Bool
    let media: XauInlineMedia?
    let open: () -> Void

    private var detail: String {
        if file.cancelled { return "Transferência cancelada" }
        if file.codeKind != nil {
            if file.open_count == 1 { return "Vista" }
            if !file.ready { return "A receber informação do ficheiro…" }
            return "Toca para desbloquear"
        }
        if !file.supported { return "Ficheiro indisponível nesta versão" }
        if file.open_count == 1 { return file.single == .listenOnce ? "Ouvida" : "Vista" }
        if !file.ready { return "A receber informação do ficheiro…" }
        if file.restricted {
            if outgoing { return "Enviada" }
            return canOpen ? "Toca para abrir" : "Indisponível"
        }
        if let seconds = file.duration { return xauVoiceTime(seconds) + " · " + xauFileSize(file.size) }
        return xauFileSize(file.size)
    }

    private var title: String {
        if let kind = file.codeKind { return kind.attachmentTitle }
        if file.restricted { return file.single?.label ?? "Conteúdo protegido" }
        switch file.kind {
        case "voice": return "Mensagem de voz"
        case "video": return "Vídeo"
        case "image": return "Fotografia"
        default: return file.name
        }
    }

    var body: some View {
        if canOpen, let media, file.offersInlineAction(caption: caption) {
            if file.kind == "voice", let seconds = file.duration {
                XauInlineVoice(seconds: seconds, media: media, open: open)
                    .id(file.name)
            } else {
                HStack(alignment: .bottom, spacing: 4) {
                    attachment
                    if let access = media.sticker {
                        XauFavoriteStickerButton(data: nil, access: access, fetch: media.fetch)
                            .id(file.name)
                    }
                }
            }
        } else {
            attachment
        }
    }

    @ViewBuilder private var attachment: some View {
        if file.sticker(caption: caption), let data = ConversationAttachment.previewBytes(file.preview), !data.isEmpty {
            Button(action: open) {
                XauAttachmentImage(data: data, pixels: 360)
                    .frame(maxWidth: 180, maxHeight: 180)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canOpen)
            .accessibilityLabel("Autocolante")
            .accessibilityHint("Abrir autocolante")
            .accessibilityIdentifier("message.sticker")
        } else {
            ordinary
        }
    }

    private var ordinary: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 6) {
                if (file.kind == "image" || file.kind == "video"), !file.cancelled, !file.restricted,
                   let data = ConversationAttachment.previewBytes(file.preview) {
                    XauAttachmentImage(data: data, pixels: 480)
                        .frame(maxWidth: 232, maxHeight: 240)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                HStack(spacing: 9) {
                    Image(systemName: file.cancelled ? "xmark.circle" : (file.codeKind != nil ? "lock.doc.fill" :
                        (file.single?.icon ?? (file.kind == "voice" ? "waveform" : "arrow.down.circle"))))
                        .font(.title2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: title)
                            .font(.subheadline.weight(.medium)).lineLimit(2).truncationMode(.middle)
                        Text(verbatim: detail).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!canOpen)
        .accessibilityIdentifier("message.attachment")
    }
}

private struct XauInlineVoice: View {
    let seconds: Int
    let media: XauInlineMedia
    let open: () -> Void
    @Environment(\.scenePhase) private var scene
    @State private var data: Data?
    @State private var request: UUID?
    private var loading: Bool { request != nil }
    @State private var issue: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                if data != nil {
                    Label("Mensagem de voz", systemImage: "waveform").font(.subheadline)
                } else if loading {
                    ProgressView("A carregar…").font(.footnote)
                } else {
                    Button {
                        issue = nil
                        request = UUID()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "play.circle.fill").font(.title2)
                            Text("Ouvir").font(.subheadline.weight(.medium))
                            Text(verbatim: xauVoiceTime(seconds)).monospacedDigit().font(.footnote)
                        }
                        .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .disabled(scene != .active)
                    .accessibilityIdentifier("message.voice.listen")
                }
                Spacer(minLength: 0)
                Button(action: open) {
                    Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("Abrir anexo de voz")
                .disabled(loading)
            }
            if let data { XauVoicePlayer(data: data, seconds: seconds, autoplay: true) }
            if let issue { Text(verbatim: issue).foregroundStyle(.secondary).font(.footnote) }
        }
        .frame(maxWidth: 250)
        .buttonStyle(.plain)
        .privacySensitive()
        .task(id: request) { [request] in
            guard let request, scene == .active, self.request == request else { return }
            defer { if self.request == request { self.request = nil } }
            do {
                let bytes = try await media.fetch()
                guard !Task.isCancelled, scene == .active, self.request == request else { return }
                data = bytes
            } catch {
                guard !Task.isCancelled, scene == .active, self.request == request else { return }
                issue = attachmentIssue(error, sending: false)
            }
        }
        .onDisappear { clear() }
        .onChange(of: scene) { if $0 != .active { clear() } }
        // The player handles interruptions after it mounts. A pending
        // download must also lose permission to start on a different route.
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { _ in
            if loading { clear() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { note in
            if loading, (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt)
                == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue { clear() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .xauVoiceWillRecord)) { _ in clear() }
        .onReceive(NotificationCenter.default.publisher(for: .xauVoiceWillPlay)) { _ in
            if loading && data == nil { clear() }
        }
    }

    private func clear() {
        request = nil
        data = nil
    }
}
