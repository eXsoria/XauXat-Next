// XauXat 0.0.1 8d263036 · FullScreenMediaView.swift and Helpers/AppSheet.swift.
// Evgeny, copyright © 2022 SimpleX Chat. See ios/NOTICE.md and LICENSE.reference.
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
    @State private var pressed = false

    private var displayingPhoto: Bool {
        authorized && !preparing && problem == nil &&
        (mode == .pressToView || (mode == .viewOnce && image != nil))
    }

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
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .topTrailing) {
                        if file.allow_save == true {
                            Button { if authorized { exporting = true } } label: {
                                Label("Guardar", systemImage: "square.and.arrow.down")
                                    .font(.body.weight(.semibold))
                                    .foregroundColor(.white)
                            }
                            .accessibilityLabel("Guardar em Ficheiros")
                            .padding(.top, 18)
                            .padding(.trailing, 18)
                            .fileExporter(isPresented: $exporting, document: XauAttachmentExport(bytes: image),
                                          contentType: .data, defaultFilename: "Imagem." + suffix(image)) { _ in
                                close()
                            }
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
        .padding(displayingPhoto ? 0 : 22)
        .background { if displayingPhoto { Color.black.ignoresSafeArea() } }
        .toolbar(displayingPhoto ? .hidden : .automatic, for: .navigationBar)
        .overlay(alignment: .topLeading) {
            if displayingPhoto {
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .padding(.top, 8)
                .padding(.leading, 8)
                .accessibilityLabel("Fechar fotografia protegida")
            }
        }
        .privacySensitive()
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.userDidTakeScreenshotNotification)) { _ in
            if displayingPhoto { close() }
        }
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
                VStack(spacing: 14) {
                    Image(systemName: "hand.tap.fill")
                        .font(.system(size: 34, weight: .medium))
                    Text("Mantém premido para ver")
                        .font(.headline)
                    Text("Solta para fechar")
                        .font(.subheadline)
                        .foregroundColor(.white.opacity(0.7))
                }
                .foregroundColor(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onLongPressGesture(
            minimumDuration: .infinity,
            maximumDistance: 36,
            perform: {},
            onPressingChanged: { pressing in
                pressed = pressing && authorized
            }
        )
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
        pressed = false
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
