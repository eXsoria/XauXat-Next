// UI from eXsoria/XauXat 8d263036, Chat/ChatInfoView.swift (ChatAutoDeleteSheet). AGPL-3.0, see ios/NOTICE.md.
// ChatAutoDeleteSheet, XauXat 370. See ios/NOTICE.md.
import SwiftUI

@MainActor
struct XauContactRetention: View {
    @ObservedObject var chat: PairedConversation
    let bookmark: ConversationBookmark
    @State private var selected: ContactRetention.Choice
    @State private var proposed: ContactRetention.Choice?
    @State private var approved: ContactRetention?
    @State private var saving: Task<Void, Never>?
    @State private var failed = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @Environment(\.dynamicTypeSize) private var size

    init(chat: PairedConversation, bookmark: ConversationBookmark, original: ContactRetention) {
        self.chat = chat
        self.bookmark = bookmark
        _selected = State(initialValue: original.choice)
    }

    private var current: ContactRetention? {
        scene == .active ? chat.messages(in: bookmark)?.localRetention : nil
    }

    var body: some View {
        if #available(iOS 16.0, *) {
            form.presentationDetents(size.isAccessibilitySize ? [.large] : [.height(370), .large])
                .presentationDragIndicator(.visible)
        } else { form }
    }

    private var form: some View {
        NavigationView {
            XauXatSettingsPage {
                XauXatSettingsSection {
                    Picker("Apagar mensagens após", selection: $selected) {
                        ForEach(ContactRetention.Choice.allCases, id: \.self) { value in
                            Text(verbatim: value.title).tag(value)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.wheel)
                    .disabled(saving != nil || approved != nil)
                } header: {
                    Text("Apagar mensagens após")
                } footer: {
                    Text("Apaga apenas as mensagens desta conversa guardadas neste dispositivo.")
                }
            }
            .navigationTitle("Eliminação automática")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }.disabled(saving != nil)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Concluído") {
                        guard let current, selected != current.choice else { return }
                        proposed = selected
                        approved = current
                    }
                    .disabled(saving != nil || current == nil || current?.choice == selected || !chat.canEraseMessage)
                }
            }
            .overlay { if saving != nil { ProgressView() } }
            .alert(selected.deletes ? "Apagar mensagens automaticamente?" : "Desativar a eliminação automática?",
                   isPresented: Binding(get: { approved != nil }, set: { if !$0 { approved = nil } }),
                   presenting: approved) { view in
                Button(selected.deletes ? "Apagar mensagens" : "Desativar", role: .destructive) {
                    if let proposed { save(proposed, confirmed: view) }
                }
                Button("Cancelar", role: .cancel) {}
            } message: { _ in
                if selected.deletes {
                    Text("\(selected.title)\n\nAs mensagens mais antigas serão apagadas deste dispositivo. Esta ação é irreversível.")
                } else {
                    Text("O histórico deixa de ter um prazo de eliminação local.")
                }
            }
            .alert("Não foi possível aplicar o prazo", isPresented: $failed) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Verifica se o histórico mudou e volta a confirmar.")
            }
        }
        .navigationViewStyle(.stack)
        .interactiveDismissDisabled(saving != nil)
        .onChange(of: current == nil) { if $0 { cancel() } }
        .onDisappear { cancel() }
    }

    private func save(_ choice: ContactRetention.Choice, confirmed: ContactRetention) {
        guard saving == nil, scene == .active else { return }
        saving = Task { @MainActor in
            defer { saving = nil }
            do {
                try await chat.saveRetention(choice, approved: confirmed, in: bookmark)
                if !Task.isCancelled { dismiss() }
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }

    private func cancel() {
        approved = nil
        proposed = nil
        saving?.cancel()
    }
}
