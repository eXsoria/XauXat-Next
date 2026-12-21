// XauXat 141caa446 · SimpleX SE/ShareView presentation, in-app only.
// The extension has no entitlements here. Only the built-in synthetic sample is accessible.
import SwiftUI

struct DemoShare: View {
    @Binding var inbox: DemoInbox
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var target: String?
    @State private var caption = ""
    @State private var refused = false

    private var allowed: [DemoThread] {
        inbox.threads.filter { !$0.isVault && !$0.isLocked && !$0.isArchived && !$0.isBlocked && $0.canSend }
    }

    var body: some View {
        NavigationView {
            Group {
                if inbox.access.has(.app) || refused {
                    Text("Partilha desativada. Verifica o bloqueio da aplicação ou o destino nas Definições.")
                        .padding()
                } else {
                    VStack {
                        List(allowed) { thread in
                            Button { target = thread.id } label: {
                                HStack {
                                    XauXatAvatar(name: thread.name, size: 36)
                                    Text(thread.name)
                                    Spacer()
                                    Image(systemName: target == thread.id ? "largecircle.fill.circle" : "circle")
                                }
                            }.accessibilityIdentifier("share.\(thread.id)")
                        }
                        HStack(spacing: 12) {
                            SampleThumbnail(asset: DemoAsset.gallery[0]).frame(width: 50, height: 50)
                            TextField("Legenda do exemplo", text: $caption)
                            Button(action: submit) { Image(systemName: "arrow.up.circle.fill").font(.title) }
                                .disabled(target == nil)
                                .accessibilityLabel("Partilhar amostra local")
                        }.padding()
                    }
                }
            }
            .navigationTitle("Partilhar")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } } }
        }
        .navigationViewStyle(.stack)
        .onChange(of: phase) { phase in
            if phase == .background { target = nil; caption = ""; dismiss() }
        }
    }

    private func submit() {
        guard !inbox.access.has(.app), let target, allowed.contains(where: { $0.id == target }),
              inbox.commitMedia([DemoAsset.gallery[0]], to: target, caption: caption, quoting: nil,
                                protection: .normal, code: nil, consumeDraft: false) else {
            refused = true
            return
        }
        dismiss()
    }
}
