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

@MainActor
struct XauRoomFileSheet<Store: ObservableObject>: View {
    // Keep observing the catalogue even after the sheet was presented.
    // A changed row or a revoked room grant must hide any decoded bytes.
    @ObservedObject var store: Store
    let selection: XauRoomFileSelection
    let recipient: String
    let transfers: XauFileTransfers
    var sticker: XauStickerAccess? = nil
    let current: () -> Bool
    let upload: (XauPickedAttachment, String) async throws -> Void
    let download: (GroupResponse.Row) async throws -> Data
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @State private var task: Task<Void, Never>?

    private var available: Bool { scene == .active && current() }

    var body: some View {
        NavigationView {
            Group {
                if available {
                    switch selection.action {
                    case let .send(files):
                        XauAttachmentBatch(recipient: recipient, files: files, task: $task, transfers: transfers,
                                           supportsSingle: false, current: current, upload: upload)
                    case let .open(row):
                        if let file = row.file, file.available {
                            XauReceivedFile(file: file, transfers: transfers, sticker: sticker) {
                                guard available else { throw PairedFailure.closed }
                                let data = try await download(row)
                                guard available else { throw PairedFailure.closed }
                                return data
                            }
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
