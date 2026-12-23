// An inbox belongs to one open room and the role that opened it.
import SwiftUI

struct XauGroupReportInbox: View {
    private struct Confirmation: Identifiable {
        enum Action { case archive, moderate(GroupResponse.MessageTarget) }
        let id = UUID()
        let report: GroupResponse.Report
        let action: Action
    }

    @ObservedObject var groups: XauGroups
    @ObservedObject var profile: XauProfile
    let request: XauGroupReportSheet
    @Environment(\.scenePhase) private var scene
    @Environment(\.dismiss) private var dismiss
    @State private var reports: [GroupResponse.Report]?
    @State private var revision = UUID()
    @State private var archived = false
    @State private var confirmation: Confirmation?
    @State private var changing = false
    @State private var issue: String?

    private var active: Bool { scene == .active && request.valid(groups, profile) }
    private var visible: [GroupResponse.Report] {
        guard active, let reports else { return [] }
        return reports.reversed().filter { $0.archived == archived }
    }

    var body: some View {
        NavigationView {
            List {
                if active {
                    Picker("Denúncias", selection: $archived) {
                        Text("Ativas").tag(false)
                        Text("Arquivadas").tag(true)
                    }
                    .pickerStyle(.segmented)
                    if let issue {
                        Text(verbatim: issue).foregroundStyle(.red).font(.footnote)
                        Button("Atualizar") { Task { await load() } }
                    }
                    if reports == nil && issue == nil { ProgressView() }
                    else if visible.isEmpty && issue == nil {
                        Text(archived ? "Sem denúncias arquivadas" : "Sem denúncias ativas")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(visible) { report in card(report) }
                }
            }
            .navigationTitle(request.scope.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Fechar") { dismiss() }.disabled(changing) }
                ToolbarItem(placement: .confirmationAction) {
                    Button { Task { await load() } } label: { Image(systemName: "arrow.clockwise") }
                        .accessibilityLabel("Atualizar denúncias")
                        .disabled(changing)
                }
            }
            .task { await load() }
            .refreshable { await load() }
            .alert("Confirmar ação", isPresented: Binding(
                get: { confirmation.map(accepts) == true },
                set: { if !$0 { confirmation = nil } }
            ), presenting: confirmation) { action in
                switch action.action {
                case .archive: Button("Arquivar") { apply(action) }
                case .moderate: Button("Moderar", role: .destructive) { apply(action) }
                }
                Button("Cancelar", role: .cancel) {}
            } message: { action in
                switch action.action {
                case .archive: Text("Arquivar esta denúncia apenas neste dispositivo? A mensagem no grupo fica como está.")
                case .moderate:
                    Text("Eliminar a mensagem original para o grupo? Se a eliminação completa estiver desativada, os membros poderão revelar a mensagem. O comentário da denúncia mantém-se privado.")
                }
            }
            .onChange(of: confirmation.map(accepts)) { if $0 == false { confirmation = nil } }
        }
        .navigationViewStyle(.stack)
        .privacySensitive()
        .interactiveDismissDisabled(changing)
        .onDisappear {
            request.permit.revoke()
            revision = UUID()
            reports = nil
            confirmation = nil
        }
    }

    @ViewBuilder private func card(_ report: GroupResponse.Report) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Label(report.reason.title, systemImage: "flag").font(.headline)
                if !report.comment.isEmpty { Text(verbatim: report.comment) }
                if let status = report.status { Text(verbatim: status).font(.caption).foregroundStyle(.secondary) }
            }
            if let original = report.original(in: groups.history) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: original.quoteAuthor).font(.subheadline.bold()).foregroundStyle(.secondary)
                    Text(verbatim: original.text)
                }
            } else {
                Text("Mensagem original indisponível").italic().foregroundStyle(.secondary)
            }
            if let target = report.moderation(in: groups.history, scope: request.scope) {
                Button(role: .destructive) {
                    confirmation = .init(report: report, action: .moderate(target))
                } label: { Label("Moderar mensagem", systemImage: "flag") }
                .disabled(changing || groups.busy)
                .accessibilityIdentifier("group.report.moderate")
            }
            if !report.archived {
                Button { confirmation = .init(report: report, action: .archive) } label: {
                    Label("Arquivar denúncia", systemImage: "archivebox")
                }
                .disabled(changing || groups.busy)
                .accessibilityIdentifier("group.report.archive")
            }
        } header: {
            HStack {
                Text(verbatim: report.outgoing ? "Tu" : (report.name ?? "Membro"))
                Spacer()
                if let date = report.date {
                    Text(date, style: .date)
                    Text(date, style: .time)
                }
            }
        }
    }

    private func accepts(_ choice: Confirmation) -> Bool {
        guard active, !changing, !groups.busy, visible.contains(choice.report) else { return false }
        switch choice.action {
        case .archive: return !choice.report.archived
        case .moderate(let target):
            guard let current = choice.report.moderation(in: groups.history, scope: request.scope) else { return false }
            return current.id == target.id && groups.message(target)?.moderatable == true
        }
    }

    @MainActor private func load(afterChange: Bool = false) async {
        guard active, !changing || afterChange else { return }
        let ticket = UUID()
        revision = ticket
        do {
            let list = try await groups.reports(in: request.scope, permit: request.permit)
            guard active, revision == ticket, !Task.isCancelled else { return }
            reports = list
            issue = nil
        } catch {
            guard active, revision == ticket, !Task.isCancelled else { return }
            reports = nil
            issue = "Não foi possível ler as denúncias deste grupo."
        }
    }

    private func apply(_ choice: Confirmation) {
        guard accepts(choice) else { return }
        changing = true
        revision = UUID()
        issue = nil
        Task { @MainActor in
            defer { changing = false }
            guard active else { return }
            do {
                switch choice.action {
                case .archive:
                    try await groups.archiveReport(choice.report, in: request.scope, permit: request.permit)
                case .moderate(let target):
                    try await groups.moderateReport(choice.report, in: request.scope,
                                                    target: target, permit: request.permit)
                }
                guard active else { return }
                await load(afterChange: true)
            } catch {
                if active { issue = "Atualiza as denúncias e confirma as permissões do grupo." }
            }
        }
    }
}
