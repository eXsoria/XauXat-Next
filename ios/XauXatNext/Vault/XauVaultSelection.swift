// Selection follows the personal vault flow of XauXatHomeView in 370.
// Credentials are collected before the first change. See ios/NOTICE.md.
import SwiftUI

struct XauVaultSelection: Identifiable {
    let selection: PersonalVault.Selection
    let scope: PersonalVault.Scope
    let requests: [VaultRequest]
    var id: UUID { selection.id }

    init(selection: PersonalVault.Selection, account: ProfilePermit) {
        let scope = PersonalVault.Scope(owner: selection.owner, account: account)
        self.selection = selection
        self.scope = scope
        requests = selection.targets.map {
            VaultRequest(scope: scope, previous: selection.previous, header: $0, action: .clear)
        }
    }
}

@MainActor
struct XauVaultSelectionSheet: View {
    let batch: XauVaultSelection
    @ObservedObject var profile: XauProfile
    let current: (Int) -> Bool
    let completed: (UUID) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @State private var approvals: [PersonalVault.ClearAuthorization] = []
    @State private var count = 0
    @State private var failure: String?
    @State private var processing = false
    @State private var stopping = false
    @State private var finished = false

    private var active: Bool {
        scene == .active && profile.slotID == batch.selection.owner &&
            UIApplication.shared.isProtectedDataAvailable && UIApplication.shared.applicationState == .active
    }

    var body: some View {
        ZStack {
            if !active || finished {
                Color.clear
            } else if let failure {
                VStack(spacing: 22) {
                    Text("Limpeza interrompida").font(.title2.bold())
                    Text(verbatim: failure)
                    Button("Fechar") { dismiss() }
                }
                .multilineTextAlignment(.center).padding(22)
            } else if batch.requests.indices.contains(approvals.count) {
                let request = batch.requests[approvals.count]
                PersonalVaultView(request: request, profile: profile, batch: batch.selection) { item in
                    guard active, current(0), batch.requests.indices.contains(approvals.count),
                          batch.requests[approvals.count].id == request.id, item.header == request.header
                    else { stop(PersonalVault.Failure.stale.message); return }
                    approvals.append(item)
                }
                .id(request.id)
            } else {
                VStack(spacing: 18) {
                    ProgressView("A limpar cofres…", value: Double(count), total: Double(batch.requests.count))
                    Button("Parar depois deste cofre") { stopping = true }
                        .disabled(stopping)
                }
                .padding(22)
                .task { await commit() }
            }
        }
        .privacySensitive()
        .interactiveDismissDisabled(processing)
        .onChange(of: active) { if !$0 { close() } }
        .onDisappear { invalidate() }
    }

    private func commit() async {
        guard !processing, failure == nil else { return }
        processing = true
        defer { processing = false }
        do {
            for (index, request) in batch.requests.enumerated() {
                guard !stopping else { stop("Operação cancelada."); return }
                guard active, current(index), !Task.isCancelled else { throw PersonalVault.Failure.stale }
                try await VaultStore.shared.clear(batch.scope, selection: batch.selection,
                                                  authorized: approvals, at: index)
                guard active, !Task.isCancelled else { return }
                count = index + 1
                completed(request.vault)
            }
            close()
        } catch {
            if active && !Task.isCancelled {
                stop((error as? PersonalVault.Failure)?.message ?? PersonalVault.Failure.unavailable.message)
            }
        }
    }

    private func stop(_ message: String) {
        failure = "Cofres limpos: \(count) de \(batch.requests.count). \(message)"
        invalidate()
    }

    private func invalidate() {
        batch.scope.view.revoke()
        approvals.removeAll()
    }

    private func close() {
        finished = true
        invalidate()
        dismiss()
    }
}
