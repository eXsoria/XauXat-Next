// UI from eXsoria/XauXat 8d263036, Chat/ChatItem/FullScreenMediaView.swift (Evgeny, SimpleX Chat 2022). AGPL-3.0, see ios/NOTICE.md.
import SwiftUI

struct XauRoomFileSelection: Identifiable {
    enum Action {
        case send([XauPickedAttachment])
        case open(GroupResponse.Row)
    }

    let id = UUID()
    let owner: UUID
    let room: XauCatalogueQueue
    let session: UUID
    let action: Action
}

/// The sheet keeps its original grant. Every page also needs its own
/// current, readable revision before, during and after a download.
@MainActor
struct XauRoomGallery {
    typealias Row = GroupResponse.Row
    let rows: () -> [Row]
    let permits: (Row) -> Bool
    let fetch: (Row) async throws -> Data

    func accepts(_ row: Row) -> Bool {
        guard let file = row.file, file.available, !file.sticker(caption: row.text),
              file.kind == "image" || file.kind == "video" else { return false }
        return permits(row)
    }

    func adjacent(to source: Row, previous: Bool) -> Row? {
        let items = rows()
        guard accepts(source), let index = items.firstIndex(where: { $0.sameRevision(as: source) }) else {
            return nil
        }
        if previous { return items[..<index].last(where: { accepts($0) }) }
        return items[(index + 1)...].first(where: { accepts($0) })
    }

    func read(_ row: Row) async throws -> Data {
        guard !Task.isCancelled, accepts(row) else { throw PairedFailure.closed }
        let bytes = try await fetch(row)
        guard !Task.isCancelled, accepts(row) else { throw PairedFailure.closed }
        return bytes
    }
}

@MainActor
struct XauRoomFileSheet<Store: ObservableObject>: View {
    // Keep observing the catalogue even after the sheet was presented.
    // A changed row or a revoked room grant must hide any decoded bytes.
    @ObservedObject var store: Store
    let selection: XauRoomFileSelection
    let recipient: String
    let transfers: XauFileTransfers
    var sticker: XauStickerAccess? = nil
    var gallery: XauRoomGallery? = nil
    let current: () -> Bool
    let upload: (XauPickedAttachment, String) async throws -> Void
    let download: (GroupResponse.Row) async throws -> Data
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @State private var task: Task<Void, Never>?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var page: GroupResponse.Row?
    @State private var previous = false

    private var available: Bool {
        guard scene == .active, current() else { return false }
        if let page { return gallery?.accepts(page) == true }
        return true
    }

    private func paging(from row: GroupResponse.Row) -> ((Bool) -> Void)? {
        guard let gallery, gallery.accepts(row) else { return nil }
        return { back in
            guard available, let next = gallery.adjacent(to: row, previous: back) else { return }
            previous = back
            withAnimation(reduceMotion ? nil : .easeIn(duration: 0.2)) { page = next }
        }
    }

    private func read(_ row: GroupResponse.Row) async throws -> Data {
        guard available else { throw PairedFailure.closed }
        let data: Data
        if let page {
            guard page.sameRevision(as: row), let gallery else { throw PairedFailure.closed }
            data = try await gallery.read(row)
        } else {
            guard case let .open(original) = selection.action, original.sameRevision(as: row)
            else { throw PairedFailure.closed }
            data = try await download(row)
        }
        guard !Task.isCancelled, available else { throw PairedFailure.closed }
        return data
    }

    var body: some View {
        NavigationView {
            Group {
                if available {
                    switch selection.action {
                    case let .send(files):
                        XauAttachmentBatchView(recipient: recipient, files: files, task: $task, transfers: transfers,
                                           direct: false, current: current, upload: upload)
                    case let .open(original):
                        let row = page ?? original
                        if let file = row.file, file.available {
                            XauReceivedFile(file: file, transfers: transfers, sticker: page == nil ? sticker : nil,
                                            onPage: paging(from: row)) {
                                try await read(row)
                            }
                            .id(row.id)
                            .transition(.asymmetric(insertion: .move(edge: previous ? .leading : .trailing),
                                                    removal: .move(edge: previous ? .trailing : .leading)))
                        } else { missing }
                    }
                } else { missing }
            }
            .id(selection.id)
            .navigationTitle("Anexo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if let task {
                        Button("Parar envio", role: .destructive) { task.cancel() }
                            .accessibilityIdentifier("attachment.cancelTransfer")
                    } else {
                        Button("Fechar") { dismiss() }
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
        .interactiveDismissDisabled(task != nil)
        .onChange(of: available) { if !$0 { task?.cancel(); dismiss() } }
        .onDisappear { task?.cancel() }
        .privacySensitive()
    }

    private var missing: some View {
        Text("Este anexo já não está disponível.").foregroundStyle(.secondary)
    }
}
