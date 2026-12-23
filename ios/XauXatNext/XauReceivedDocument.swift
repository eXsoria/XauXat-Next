import SwiftUI

/// Opening a large direct document fetches it into the encrypted cache.
/// Only a separate, explicit export action produces a file for the system.
@MainActor
struct XauReceivedDocument: View {
    let file: ConversationAttachment
    let transfers: XauFileTransfers
    let fetch: (Bool) async throws -> XauDocumentExport?
    @Environment(\.scenePhase) private var scene
    @State private var document: XauDocumentExport?
    @State private var ready = false
    @State private var working = true
    @State private var request = UUID()
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "doc.fill").font(.system(size: 60)).foregroundStyle(.secondary)
            Text(verbatim: file.name).font(.headline).lineLimit(3).truncationMode(.middle)
            Text(verbatim: xauFileSize(file.size)).foregroundStyle(.secondary)
            if let problem { Text(verbatim: problem).font(.footnote).foregroundStyle(.red) }
            if working {
                XauTransferStatus(transfers: transfers, pending: ready ? "A preparar…" : "A abrir…")
            } else if ready {
                Button(action: start) {
                    Label("Guardar em Ficheiros", systemImage: "square.and.arrow.up")
                }.buttonStyle(.bordered)
            } else {
                Button("Tentar novamente", action: start)
            }
        }
        .padding(22)
        .privacySensitive()
        .task(id: request) {
            guard working, scene == .active else { return }
            let saving = ready
            do {
                let output = try await fetch(saving)
                guard !Task.isCancelled, scene == .active else { return }
                guard saving == (output != nil) else { throw PairedFailure.invalid }
                ready = true
                document = output
            } catch {
                guard !Task.isCancelled, scene == .active else { return }
                problem = attachmentIssue(error, sending: false)
            }
            working = false
        }
        .sheet(item: $document) { output in
            TransferExporter(url: output.url) { _ in
                if document?.id == output.id { document = nil }
            }
            .onDisappear { output.discard() }
        }
        .onChange(of: scene) { phase in
            if phase != .active {
                document?.discard()
                document = nil
            }
        }
    }

    private func start() {
        guard !working, document == nil, scene == .active else { return }
        working = true
        problem = nil
        request = UUID()
    }
}
