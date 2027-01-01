// Separate report editor and explicit support handoff from XauXat 370.
import SwiftUI

struct XauGroupReportSheet: Identifiable {
    enum Kind {
        case reason(GroupResponse.MessageTarget)
        case editor(GroupResponse.ReportDraft)
        case support(GroupResponse.MessageTarget)
        case inbox
        case memberSupport
    }

    let id = UUID()
    let permit = ProfilePermit()
    let scope: GroupResponse.ReportScope
    let kind: Kind

    @MainActor
    func valid(_ groups: XauGroups, _ profile: XauProfile) -> Bool {
        guard profile.slotID == scope.account, groups.reportScope == scope,
              (try? permit.check()) != nil else { return false }
        switch kind {
        case .reason(let target): return groups.reportDestination(target) == .moderators
        case .editor(let draft): return groups.reportDestination(draft.target) == .moderators
        case .support(let target): return groups.reportDestination(target) == .support
        case .inbox: return true
        case .memberSupport: return groups.supportScope == scope
        }
    }
}

struct XauGroupReportPresenter: ViewModifier {
    @ObservedObject var groups: XauGroups
    @ObservedObject var directory: XauConversations
    @ObservedObject var profile: XauProfile
    @Binding var sheet: XauGroupReportSheet?
    @Environment(\.scenePhase) private var scene

    private var valid: Bool {
        scene == .active && sheet?.valid(groups, profile) == true
    }

    private var choosing: Bool {
        if case .reason = sheet?.kind { return true }
        return false
    }

    private func close() {
        sheet?.permit.revoke()
        sheet = nil
    }

    func body(content: Content) -> some View {
        content
            .confirmationDialog("Qual é o motivo da denúncia?", isPresented: Binding(
                get: { choosing && valid },
                set: { if !$0 && choosing { sheet = nil } }
            ), titleVisibility: .visible, presenting: sheet) { selection in
                ForEach(GroupResponse.ReportReason.allCases) { reason in
                    Button(reason.title) {
                        guard case .reason(let target) = selection.kind, scene == .active,
                              selection.valid(groups, profile) else { return }
                        let draft = GroupResponse.ReportDraft(scope: selection.scope, target: target, reason: reason)
                        sheet = .init(scope: selection.scope, kind: .editor(draft))
                    }
                }
                Button("Cancelar", role: .cancel) {}
            }
            .sheet(item: Binding<XauGroupReportSheet?>(
                get: { choosing || !valid ? nil : sheet },
                set: { if $0 == nil && !choosing { close() } }
            )) { request in
                if request.valid(groups, profile), scene == .active {
                    switch request.kind {
                    case .reason: EmptyView()
                    case .support:
                        // No name, message, reason or comment enters support.
                        XauSupport(origin: .moderator)
                            .environmentObject(profile).environmentObject(directory)
                    case .editor(let draft):
                        XauGroupReportEditor(groups: groups, profile: profile, request: request, draft: draft)
                    case .inbox:
                        XauGroupReportInbox(groups: groups, profile: profile, request: request)
                    case .memberSupport:
                        XauGroupMemberSupport(groups: groups, profile: profile, request: request)
                    }
                }
            }
            .onChange(of: valid) { if !$0 && !valid { close() } }
    }
}

// GroupReportView + ContextItemView · eXsoria/XauXat 8d263036.
// JRoberts, copyright © 2022 SimpleX Chat. AGPL-3.0-only.
private struct XauGroupReportEditor: View {
    @AppStorage("XauXatNext.showReportReceipt") private var showReceipt = true
    @ObservedObject var groups: XauGroups
    @ObservedObject var profile: XauProfile
    let request: XauGroupReportSheet
    let draft: GroupResponse.ReportDraft
    @Environment(\.scenePhase) private var scene
    @Environment(\.dismiss) private var dismiss
    @State private var comment = ""
    @State private var sending = false
    @State private var saved = false
    @State private var checkInbox = false
    @State private var error: String?

    private var active: Bool { scene == .active && request.valid(groups, profile) }
    private var canSend: Bool {
        active && !groups.busy && !sending && !saved && !checkInbox && draft.reason.accepts(comment)
    }

    var body: some View {
        NavigationView {
            Form {
                if active {
                    Section {
                        contextItem
                        Text(verbatim: draft.reason.title)
                    } header: {
                        Text("A tua denúncia")
                    }
                    Section {
                        TextEditor(text: $comment)
                            .frame(minHeight: 80)
                            .accessibilityLabel("Descrição")
                            .accessibilityIdentifier("group.report.comment")
                    } header: {
                        HStack {
                            Text("Descrição")
                            if draft.reason == .other { Text("Obrigatória") }
                        }
                    } footer: {
                        VStack(alignment: .leading, spacing: 8) {
                            if comment.utf8.count > GroupResponse.ReportReason.limit {
                                Text("Encurta a descrição. O limite é de 1024 bytes.").foregroundStyle(.red)
                            }
                            Text("Os moderadores, administradores e proprietários do grupo vão ver o teu perfil no grupo, a mensagem selecionada, o motivo e o teu comentário.")
                        }
                    }
                    Section("Enviar denúncia aos moderadores?") {
                        Button("Enviar denúncia", role: .destructive, action: submit)
                            .accessibilityIdentifier("group.report.send")
                            .disabled(!canSend)
                        if sending { ProgressView() }
                        if let error { Text(verbatim: error).foregroundStyle(.red).font(.footnote) }
                    }
                }
            }
            .disabled(sending || saved)
            .navigationTitle("Denunciar mensagem")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }.disabled(sending)
                }
            }
            .alert("Denúncia guardada", isPresented: $saved) {
                Button("Não voltar a mostrar") {
                    showReceipt = false
                    dismiss()
                }
                Button("OK") { dismiss() }
            } message: {
                Text("Podes acompanhar o envio em «As minhas denúncias» nas opções do grupo.")
            }
        }
        .navigationViewStyle(.stack)
        .privacySensitive()
        .interactiveDismissDisabled(sending)
        .onDisappear { request.permit.revoke(); comment = "" }
    }

    private var contextItem: some View {
        HStack {
            Image(systemName: "flag")
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 16, height: 16)
                .foregroundColor(.red)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: draft.target.row.quoteAuthor)
                    .font(.caption).foregroundColor(.secondary)
                Text(verbatim: MessageFormatting.preview(draft.target.row.text, truncated: true))
                    .lineLimit(2)
            }
            Spacer()
            Button {
                withAnimation { dismiss() }
            } label: {
                Image(systemName: "multiply")
            }
            .accessibilityLabel("Cancelar denúncia")
            .buttonStyle(.borderless)
        }
        .padding(12)
        .frame(minHeight: 54)
        .frame(maxWidth: .infinity)
        .background(Color(uiColor: .tertiarySystemBackground))
    }

    private func submit() {
        guard canSend else { return }
        sending = true
        error = nil
        Task { @MainActor [comment] in
            defer { sending = false }
            guard active else { return }
            do {
                try await groups.sendReport(draft, comment: comment, permit: request.permit)
                guard active else { return }
                self.comment = ""
                if showReceipt { saved = true }
                else { dismiss() }
            } catch {
                guard active else { return }
                switch error as? PairedFailure {
                case .refused, .full, .invalid:
                    self.error = "Não foi possível guardar a denúncia. Verifica a mensagem e as permissões do grupo."
                default:
                    checkInbox = true
                    self.error = "Confirma em «As minhas denúncias» se a denúncia ficou guardada."
                }
            }
        }
    }
}
