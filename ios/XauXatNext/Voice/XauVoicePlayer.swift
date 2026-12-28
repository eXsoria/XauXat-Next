import AVFoundation
import SwiftUI

extension Notification.Name {
    static let xauVoiceWillPlay = Notification.Name("XauVoiceWillPlay")
    static let xauVoiceWillRecord = Notification.Name("XauVoiceWillRecord")
}

struct XauVoicePlayer: View {
    let data: Data
    let seconds: Int
    var speeds = true
    var autoplay = false
    @State private var playbackID = UUID()
    @State private var started = false
    @Environment(\.scenePhase) private var scene
    @AppStorage("xauxat.voiceMessage.playbackSpeed") private var speed = "normal"
    @State private var player: AVAudioPlayer?
    @State private var playing = false
    @State private var position: TimeInterval = 0
    @State private var issue = false

    private var rate: Float {
        guard speeds else { return 1 }
        switch speed {
        case "fast": return 1.5
        case "double": return 2
        default: return 1
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Button(action: toggle) {
                Image(systemName: playing ? "pause.fill" : "play.fill")
                    .font(.title3).frame(width: 40, height: 44)
            }.accessibilityLabel(playing ? "Pausar" : "Reproduzir")
            Slider(value: Binding(get: { min(position, end) }, set: {
                position = $0
                player?.currentTime = $0
            }), in: 0...end)
            .accessibilityLabel("Posição da gravação")
            .background {
                if autoplay {
                    GeometryReader { proxy in
                        Color.clear.preference(key: XauSeekBarBounds.self,
                                               value: proxy.frame(in: .global).insetBy(dx: -4, dy: -6))
                    }
                }
            }
            Text(verbatim: xauVoiceTime(position > 0 ? Int(position) : seconds))
                .monospacedDigit().font(.footnote)
            if speeds {
                Button {
                    speed = rate == 1 ? "fast" : (rate == 1.5 ? "double" : "normal")
                    player?.rate = speed == "fast" ? 1.5 : (speed == "double" ? 2 : 1)
                } label: {
                    Text(verbatim: rate == 1 ? "1×" : (rate == 1.5 ? "1,5×" : "2×"))
                        .font(.caption.bold()).frame(width: 42, height: 44)
                }.accessibilityLabel("Velocidade de reprodução")
            }
        }
        .buttonStyle(.plain)
        .onAppear {
            if autoplay && !started {
                started = true
                toggle()
            }
        }
        .onDisappear { stop() }
        .onReceive(NotificationCenter.default.publisher(for: .xauVoiceWillPlay)) { notification in
            if (notification.object as? UUID) != playbackID { stop() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .xauVoiceWillRecord)) { _ in stop() }
        .onChange(of: scene) { if $0 != .active { stop() } }
        .onChange(of: data) { _ in stop() }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { _ in stop() }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { note in
            if (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt)
                == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue { stop() }
        }
        .task(id: playing) {
            while playing, !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 120_000_000)
                guard !Task.isCancelled, playing else { return }
                if let player, player.isPlaying { position = player.currentTime }
                else { stop() }
            }
        }
        .alert("Não foi possível reproduzir a gravação.", isPresented: $issue) { Button("OK") {} }
    }

    private var end: TimeInterval { max(0.1, player?.duration ?? Double(seconds)) }

    private func toggle() {
        guard scene == .active else { return }
        if playing {
            position = player?.currentTime ?? 0
            stop(reset: false)
            return
        }
        do {
            let item = try AVAudioPlayer(data: data)
            guard item.duration.isFinite, item.duration >= max(0.1, Double(seconds) - 1),
                  item.duration <= 301 else { throw PairedFailure.invalid }
            NotificationCenter.default.post(name: .xauVoiceWillPlay, object: playbackID)
            let audio = AVAudioSession.sharedInstance()
            try audio.setCategory(.playback, mode: .spokenAudio)
            try audio.setActive(true)
            player = item
            item.enableRate = true
            item.rate = rate
            item.currentTime = position < item.duration ? position : 0
            guard item.play() else { throw PairedFailure.unavailable }
            playing = true
        } catch { stop(); issue = true }
    }

    private func stop(reset: Bool = true) {
        if let player {
            player.stop()
            self.player = nil
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        playing = false
        if reset { position = 0 }
    }
}
