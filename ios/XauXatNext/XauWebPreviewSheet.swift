import SwiftUI

struct XauWebCard: View {
    let value: XauWebPreview

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let site = XauWebPreview.Target(value.uri) {
                Label(site.host, systemImage: "link").font(.caption).foregroundStyle(.secondary)
                Text(verbatim: value.title).font(.headline).lineLimit(4)
                if !value.description.isEmpty {
                    Text(verbatim: value.description).font(.subheadline).lineLimit(5)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }
}

/// Presented only by an explicit "Pré-visualizar pelo Tor" confirmation.
/// Closing, backgrounding or losing the active account cancels this request.
@available(iOS 17.0, *)
@MainActor
struct XauWebPreviewSheet: View {
    let target: XauWebPreview.Target
    var use: ((XauWebPreview) -> Void)?
    @EnvironmentObject private var profile: XauProfile
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @State private var value: XauWebPreview?
    @State private var failed = false
    @State private var owner: UUID?
    @State private var request = UUID()

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if scene == .active, profile.slotID != nil, owner == profile.slotID {
                        Text(verbatim: target.id).font(.footnote).foregroundStyle(.secondary)
                        if let value {
                            XauWebCard(value: value)
                            Text("O título e a descrição são fornecidos pelo site.").font(.footnote)
                            if let use {
                                Button("Incluir na mensagem") {
                                    guard scene == .active, owner == profile.slotID else { return }
                                    use(value)
                                    dismiss()
                                }
                                .buttonStyle(.borderedProminent)
                                .accessibilityIdentifier("linkPreview.include")
                            }
                        } else if failed {
                            Text("Não foi possível obter a prévia pelo Tor. A ligação continua disponível no texto.")
                            Button("Tentar novamente pelo Tor") { request = UUID() }
                        } else {
                            ProgressView("A obter a prévia pelo Tor…")
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            }
            .privacySensitive()
            .navigationTitle("Prévia da ligação")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fechar") { dismiss() } } }
        }
        .navigationViewStyle(.stack)
        .task(id: request) {
            guard scene == .active, let slot = profile.slotID, owner == nil || owner == slot else {
                dismiss()
                return
            }
            owner = slot
            failed = false
            let result = try? await XauPreviewTor.request(target)
            guard !Task.isCancelled, scene == .active, slot == profile.slotID else { return }
            value = result
            failed = result == nil
        }
        .onChange(of: profile.slotID) { _ in value = nil; dismiss() }
        .onChange(of: scene) { if $0 != .active { value = nil; dismiss() } }
    }
}
