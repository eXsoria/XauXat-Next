// XauXat 370, CIImageView and CIVoiceView. See ios/NOTICE.md.
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

/// Prepare the encrypted copy on demand. Only the separate reveal action
/// spends the single opening in the engine, before bytes reach this view.
@MainActor
struct XauSinglePreview: View {
    @ObservedObject var chat: PairedConversation
    let route: UUID
    let bookmark: ConversationBookmark
    let row: XauHistory.Message.RowID
    let mode: XauSingleMode
    let file: ConversationAttachment
    @Environment(\.scenePhase) private var scene
    @Environment(\.dismiss) private var dismiss
    @State private var active = true
    @State private var preparing = true
    @State private var retry = UUID()
    @State private var opening = false
    @State private var spent = false
    @State private var problem: String?
    @State private var image: Data?
    @State private var player: AVAudioPlayer?
    @State private var exporting = false
    @GestureState private var pressed = false

    private var authorized: Bool {
        guard active, !UIScreen.main.isCaptured, scene == .active, !row.outgoing,
              let info = chat.fileInfo(row, for: route, in: bookmark),
              info.single == mode && !info.cancelled else { return false }
        return mode.permits(kind: info.kind, saving: info.allow_save == true)
    }

    var body: some View {
        VStack(spacing: 20) {
            if !authorized {
                Text("A visualização privada não está disponível.")
            } else if preparing {
                XauTransferStatus(transfers: chat.transfers, pending: "A preparar…")
            } else if mode == .pressToView && problem == nil {
                holdSurface
            } else if let image, mode == .viewOnce {
                XauAttachmentImage(data: image, pixels: 2560)
                if file.allow_save == true {
                    Button { if authorized { exporting = true } } label: {
                        Label("Guardar em Ficheiros", systemImage: "square.and.arrow.up")
                    }
                    .fileExporter(isPresented: $exporting, document: XauAttachmentExport(bytes: image),
                                  contentType: .data, defaultFilename: "Imagem." + suffix(image)) { _ in
                        close()
                    }
                }
            } else if player != nil {
                Image(systemName: "waveform").font(.largeTitle)
                Text("A reproduzir…")
                Button("Parar e fechar") { close() }
            } else if opening {
                ProgressView()
            } else if let problem {
                Text(verbatim: problem)
                if !spent { Button("Tentar novamente") { retry = UUID() } }
            } else if spent || file.open_count == 1 {
                Text("Este anexo já foi aberto.")
            } else {
                Image(systemName: mode.icon).font(.system(size: 52))
                Text(mode == .listenOnce ? "Só podes ouvir esta mensagem uma vez."
                                         : "Só podes abrir esta fotografia uma vez.")
                Button(mode.label) { Task { await reveal() } }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("attachment.reveal")
            }
        }
        .multilineTextAlignment(.center)
        .padding(22)
        .privacySensitive()
        .task(id: retry) {
            guard authorized, !spent else { preparing = false; return }
            preparing = true
            problem = nil
            defer { preparing = false }
            do {
                try await chat.prepareSingle(row, for: route, in: bookmark, mode: mode)
            } catch is CancellationError {
                problem = "Transferência cancelada. O anexo continua por abrir."
            } catch {
                problem = "Não foi possível preparar o anexo. Verifica a ligação."
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScreen.capturedDidChangeNotification)) { _ in
            if UIScreen.main.isCaptured { close() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { _ in
            if mode == .listenOnce { close() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { note in
            if mode == .listenOnce, (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt)
                == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue { close() }
        }
        .onChange(of: scene) { if $0 != .active { close() } }
        .onDisappear { clear() }
        .interactiveDismissDisabled(pressed || opening)
    }

    private var holdSurface: some View {
        ZStack {
            if pressed, let image {
                XauAttachmentImage(data: image, pixels: 2560)
            } else if opening {
                ProgressView()
            } else {
                Label("Mantém premido para ver. Ao soltares, a fotografia fecha.", systemImage: mode.icon)
                    .font(.headline)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).updating($pressed) { _, value, _ in value = true })
        .task(id: pressed) {
            guard pressed else { return }
            do { try await Task.sleep(nanoseconds: 200_000_000) } catch { return }
            if pressed && !Task.isCancelled { await reveal() }
        }
        .onChange(of: pressed) { if !$0 && spent { close() } }
    }

    private func reveal() async {
        guard !opening, !spent, !preparing, authorized, !Task.isCancelled,
              mode != .pressToView || pressed else { return }
        opening = true
        spent = true
        defer { opening = false }
        do {
            let bytes = try await chat.consumeSingle(row, for: route, in: bookmark, mode: mode)
            guard authorized, !Task.isCancelled, mode != .pressToView || pressed else { return }
            if mode == .listenOnce {
                try await play(bytes)
            } else {
                image = bytes
            }
        } catch {
            if active {
                problem = "Não foi possível abrir o anexo. Volta à conversa para consultar o estado."
            }
        }
    }

    private func play(_ bytes: Data) async throws {
        let item = try AVAudioPlayer(data: bytes)
        guard item.duration.isFinite, item.duration >= 0.1, item.duration <= 301 else { throw PairedFailure.invalid }
        let audio = AVAudioSession.sharedInstance()
        try audio.setCategory(.playback, mode: .spokenAudio)
        try audio.setActive(true)
        player = item
        item.numberOfLoops = 0
        guard item.play() else { close(); return }
        while item.isPlaying, active, authorized, !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        close()
    }

    private func suffix(_ bytes: Data) -> String {
        if bytes.starts(with: "GIF8".utf8) { return "gif" }
        return bytes.starts(with: [137, 80, 78, 71]) ? "png" : "jpg"
    }

    private func clear() {
        active = false
        if let player {
            player.stop()
            self.player = nil
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        image = nil
        exporting = false
    }

    private func close() {
        guard active else { return }
        clear()
        dismiss()
    }
}
