// XauXat 370 locked media and file rows. See ios/NOTICE.md.
import SwiftUI
import UIKit

struct XauProtectedFileDraft: Identifiable {
    let id = UUID()
    let owner: UUID
    let payload: XauCodePayload
}

@MainActor
struct XauProtectedFilePresentation: View {
    @ObservedObject var chat: PairedConversation
    let selection: XauAttachmentSelection
    let source: ConversationCodeFile
    let owner: UUID
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @State private var permit = ProfilePermit()
    @State private var envelope: XauCodeEnvelope?
    @State private var openingPhoto = false
    @State private var failure: String?
    @State private var attempt = UUID()

    private var current: Bool {
        guard scene == .active, (try? permit.check()) != nil,
              chat.codeFileOwner(for: selection.route, in: selection.bookmark) == owner,
              let file = chat.codeFileInfo(source.id, for: selection.route, in: selection.bookmark)
        else { return false }
        return source.matches(file) || (openingPhoto && source.consumed(file))
    }

    var body: some View {
        ZStack {
            if let envelope, current {
                XauCodeUnlock(envelope: envelope, owner: owner, current: { current },
                              prepare: prepare) { payload in
                    XauOpenedCodeFile(payload: payload)
                }
            } else {
                NavigationView {
                    VStack(spacing: 16) {
                        Label(source.kind.attachmentTitle, systemImage: "lock.doc.fill").font(.headline)
                        if let failure {
                            Text(verbatim: failure).font(.footnote).foregroundStyle(.secondary)
                            Button("Tentar novamente") { attempt = UUID() }
                        } else {
                            XauTransferStatus(transfers: chat.transfers, pending: "A obter o conteúdo protegido…")
                        }
                    }
                    .padding(22)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Fechar", action: close) }
                    }
                }
                .navigationViewStyle(.stack)
                .task(id: attempt) { await fetch() }
            }
        }
        .privacySensitive()
        .onChange(of: current) { if !$0 { close() } }
        .onDisappear { clear() }
    }

    private func fetch() async {
        guard current, source.available else { close(); return }
        failure = nil
        do {
            let value = try await chat.readCodeFile(source, for: selection.route, in: selection.bookmark,
                                                    owner: owner, permit: permit)
            guard !Task.isCancelled, current, value.kind == source.kind else { return }
            envelope = value
        } catch {
            guard !Task.isCancelled, current else { return }
            failure = attachmentIssue(error, sending: false)
        }
    }

    private func prepare(_ payload: XauCodePayload, authorization: ProfilePermit) async throws {
        try authorization.check()
        guard !Task.isCancelled, current, payload.kind == source.kind, !openingPhoto else { throw PairedFailure.closed }
        if source.viewOnce {
            openingPhoto = true
            try await chat.consumeCodeFile(source, for: selection.route, in: selection.bookmark,
                                           owner: owner, permit: authorization)
        }
        try authorization.check()
        guard !Task.isCancelled, current else { throw PairedFailure.closed }
    }

    private func clear() {
        permit.revoke()
        envelope = nil
        openingPhoto = false
    }

    private func close() {
        clear()
        dismiss()
    }
}

private struct XauOpenedCodeFile: View {
    let payload: XauCodePayload

    var body: some View {
        VStack(spacing: 16) {
            switch payload.kind {
            case .image:
                XauAttachmentImage(data: payload.body, pixels: 2560)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .video:
                if XauVideoData(payload.body) != nil {
                    XauMoviePlayer(data: payload.body).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else { Label("Vídeo indisponível", systemImage: "video.slash") }
            case .audio:
                XauVoicePlayer(data: payload.body, seconds: max(1, payload.duration ?? 1))
            case .file:
                XauCodeDocument(data: payload.body, name: payload.fileName ?? "Ficheiro")
            case .text:
                Text("Este anexo não está disponível.")
            }
            if let caption = payload.caption, !caption.isEmpty {
                ScrollView { Text(verbatim: caption).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(maxHeight: 120)
            }
        }
        .padding(18)
    }
}

/// Render common documents directly from memory. No plaintext URL is
/// handed to Quick Look or to a third-party document provider.
private struct XauCodeDocument: View {
    let data: Data
    let name: String
    @State private var page = 1
    @State private var total = 0
    @State private var bitmap: UIImage?
    @State private var failed = false
    private var suffix: String { (name as NSString).pathExtension.lowercased() }

    var body: some View {
        VStack(spacing: 12) {
            Text(verbatim: name).font(.headline).lineLimit(2).truncationMode(.middle)
            if data.starts(with: "%PDF-".utf8) {
                Group {
                    if let bitmap { Image(uiImage: bitmap).resizable().scaledToFit() }
                    else if failed { unavailable }
                    else { ProgressView() }
                }
                .task(id: page) {
                    let bytes = data, number = page
                    bitmap = nil
                    let result = await Task.detached(priority: .userInitiated) { Self.render(bytes, number) }.value
                    guard !Task.isCancelled, page == number else { return }
                    total = result?.count ?? 0
                    bitmap = result?.image
                    failed = result == nil
                }
                if total > 1 {
                    HStack {
                        Button("Anterior") { page -= 1 }.disabled(page == 1)
                        Spacer()
                        Text("\(page) de \(total)").font(.caption.monospacedDigit())
                        Spacer()
                        Button("Seguinte") { page += 1 }.disabled(page == total)
                    }
                }
            } else if ["jpg","jpeg","png","gif","heic","webp"].contains(suffix) {
                XauAttachmentImage(data: data, pixels: 2560)
            } else if ["txt","md","log","csv","json","xml","yaml","yml"].contains(suffix) {
                ScrollView {
                    Text(verbatim: String(decoding: data.prefix(262_144), as: UTF8.self))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if data.count > 262_144 { Text("Pré-visualização parcial").font(.footnote) }
                }
            } else { unavailable }
        }
    }

    private var unavailable: some View {
        Label("Sem pré-visualização para este ficheiro.", systemImage: "doc.fill")
            .font(.footnote).foregroundStyle(.secondary)
    }

    nonisolated private static func render(_ bytes: Data, _ number: Int) -> (image: UIImage, count: Int)? {
        guard let provider = CGDataProvider(data: bytes as CFData), let doc = CGPDFDocument(provider),
              (!doc.isEncrypted || doc.isUnlocked), let page = doc.page(at: number) else { return nil }
        let bounds = page.getBoxRect(.cropBox)
        guard bounds.width.isFinite, bounds.height.isFinite, bounds.width > 0, bounds.height > 0 else { return nil }
        let scale = min(3, 1800 / max(bounds.width, bounds.height))
        let size = CGSize(width: max(1, bounds.width * scale), height: max(1, bounds.height * scale))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            let canvas = context.cgContext
            let rect = CGRect(origin: .zero, size: size)
            canvas.setFillColor(UIColor.white.cgColor)
            canvas.fill(rect)
            canvas.translateBy(x: 0, y: size.height)
            canvas.scaleBy(x: 1, y: -1)
            canvas.concatenate(page.getDrawingTransform(.cropBox, rect: rect, rotate: 0, preserveAspectRatio: true))
            canvas.drawPDFPage(page)
        }
        return (image, doc.numberOfPages)
    }
}
