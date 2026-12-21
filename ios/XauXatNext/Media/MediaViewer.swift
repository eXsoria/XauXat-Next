// XauXat Next · Preview of synthetic assets. Never pass the inner caption to
// search, action menus, notifications or the operating system share sheet.
import SwiftUI

struct DemoViewer: View {
    @Binding var inbox: DemoInbox
    let threadID: String
    let messageID: UUID
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var input = ""
    @State private var unlocked: DemoMedia?
    @State private var pressed = false
    @GestureState private var touching = false
    @State private var error = ""
    @State private var progress = 0.0
    @State private var downloading = false
    @State private var playing = false
    @State private var saved = false
    @StateObject private var tones = DemoPlayer()

    private var current: DemoMedia? {
        inbox.threads.first(where: { $0.id == threadID })?.messages.first(where: { $0.id == messageID })?.media
    }

    var body: some View {
        NavigationView {
            VStack(spacing: 18) {
                if let payload = unlocked, current != nil {
                    content(payload)
                } else if let media = current {
                    switch media.status {
                    case .removed: Text("Conteúdo destruído")
                    case .exhausted: Text("Tentativas esgotadas")
                    case .viewed: Text("Conteúdo já aberto")
                    case .available:
                        if let code = media.code {
                            Image(systemName: "lock.fill").font(.largeTitle)
                            SecureField("Código", text: $input).textFieldStyle(.roundedBorder)
                                .privacySensitive().accessibilityIdentifier("viewer.code")
                            if let limit = code.limit { Text("Tentativas restantes: \(limit - media.failures)") }
                            Button("Abrir") { open() }.disabled(input.isEmpty).accessibilityIdentifier("viewer.unlock")
                        } else {
                            ProgressView().onAppear { open() }
                        }
                    }
                } else {
                    Text("Conteúdo indisponível")
                }
                if !error.isEmpty { Text(error).font(.footnote).foregroundColor(.red) }
                Text("Amostra de demonstração").font(.caption).foregroundStyle(.secondary)
            }
            .padding(22)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .privacySensitive()
            .navigationTitle("Pré-visualização")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fechar") { close() } } }
        }
        .navigationViewStyle(.stack)
        .onDisappear { pressed = false; tones.stop() }
        .onChange(of: phase) { if $0 != .active { close() } }
        .onChange(of: touching) { active in
            // GestureState is reset even when iOS cancels without calling onEnded.
            if !active && pressed { close() }
        }
        .task(id: downloading) {
            guard downloading else { return }
            while progress < 1 {
                do { try await Task.sleep(nanoseconds: 120_000_000) } catch { return }
                if Task.isCancelled || !downloading { return }
                progress = min(1, progress + 0.04)
            }
            downloading = false
        }
    }

    private func open() {
        guard let i = inbox.threads.firstIndex(where: { $0.id == threadID }),
              let j = inbox.threads[i].messages.firstIndex(where: { $0.id == messageID }),
              var media = inbox.threads[i].messages[j].media else { return }
        if let payload = media.preview(input) {
            unlocked = payload
            error = ""
        } else {
            error = "Código incorreto."
        }
        input = ""
        inbox.threads[i].messages[j].media = media
    }

    private func close() {
        pressed = false
        tones.stop()
        dismiss()
    }

    private func reveal() {
        guard phase == .active, !pressed,
              let i = inbox.threads.firstIndex(where: { $0.id == threadID }),
              let j = inbox.threads[i].messages.firstIndex(where: { $0.id == messageID }),
              var media = inbox.threads[i].messages[j].media,
              media.revealHeldPhoto() else { return }
        inbox.threads[i].messages[j].media = media
        pressed = true
    }

    private func play() {
        guard phase == .active,
              let i = inbox.threads.firstIndex(where: { $0.id == threadID }),
              let j = inbox.threads[i].messages.firstIndex(where: { $0.id == messageID }),
              var media = inbox.threads[i].messages[j].media else { return }
        guard media.playAudio(start: { tones.start($0.label, mask: $0.mask) }) else {
            error = "Não foi possível iniciar a reprodução. Tenta novamente."
            return
        }
        inbox.threads[i].messages[j].media = media
        playing = true
        error = ""
    }

    @ViewBuilder private func content(_ media: DemoMedia) -> some View {
        if let item = media.asset {
            if media.policy == .hold {
                ZStack {
                    if pressed && touching && phase == .active {
                        VStack {
                            SampleThumbnail(asset: item).aspectRatio(1, contentMode: .fit)
                            Text(media.caption)
                        }
                    } else {
                        Label("Mantém premido para ver", systemImage: "hand.tap")
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 220)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .updating($touching) { _, active, _ in active = true }
                    .onChanged { _ in reveal() }
                    .onEnded { _ in if pressed { close() } })
            } else {
                if item.kind == .file || item.kind == .video {
                    Label(item.label, systemImage: item.symbol)
                    ProgressView(value: progress)
                    if progress < 1 {
                        Button(downloading ? "Cancelar transferência" : progress > 0 ? "Retomar" : "Simular transferência") {
                            downloading.toggle()
                        }
                    } else {
                        Text("Transferência de exemplo concluída")
                    }
                }
                if item.kind == .voice || item.kind == .sound {
                    Button(action: play) { Label("Ouvir amostra", systemImage: "play.circle.fill") }
                        .disabled(playing && media.policy != .normal)
                } else if item.kind == .photo || item.kind == .sticker {
                    SampleThumbnail(asset: item).aspectRatio(1, contentMode: .fit)
                    if media.policy == .once(save: true) {
                        Button(saved ? "Guardado na demonstração" : "Guardar na demonstração") {
                            if let i = inbox.threads.firstIndex(where: { $0.id == threadID }),
                               let j = inbox.threads[i].messages.firstIndex(where: { $0.id == messageID }) {
                                inbox.threads[i].messages[j].media?.savedInDemo = item
                                saved = true
                            }
                        }.disabled(saved)
                    }
                }
            }
        }
        if media.policy != .hold && !media.caption.isEmpty {
            ScrollView { Text(media.caption).textSelection(.disabled) }
        }
    }
}

struct MediaFiles: View {
    let messages: [DemoMessage]
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        let files = messages.filter { $0.protectedContent ? $0.media?.savedInDemo != nil : $0.media?.asset != nil }
        NavigationView {
            XauXatSettingsList {
                if files.isEmpty { Text("Sem ficheiros disponíveis").foregroundStyle(.secondary) }
                ForEach(files) { message in
                    if let asset = message.protectedContent ? message.media?.savedInDemo : message.media?.asset {
                        HStack {
                            SampleThumbnail(asset: asset).frame(width: 50, height: 50)
                            Text(asset.label)
                            Spacer()
                            Text(message.time).font(.caption)
                        }
                    }
                }
            }
            .navigationTitle("Ficheiros")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fechar") { dismiss() } } }
        }
        .navigationViewStyle(.stack)
    }
}
