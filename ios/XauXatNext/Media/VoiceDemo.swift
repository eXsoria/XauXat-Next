// XauXat 141caa446 · ComposeView, VoicePreview, AudioRecPlay.
// The sample is generated locally. No microphone, voice transformation or files.
import AVFoundation
import SwiftUI

enum DemoPreset: String, CaseIterable {
    case original = "Original", veil = "Veil", alloy = "Alloy", hollow = "Hollow", wisp = "Wisp", stealth = "Stealth"
    var pitch: Float {
        switch self {
        case .veil: return -420
        case .alloy: return 320
        case .hollow: return -700
        case .wisp: return 610
        default: return 0
        }
    }
}

final class DemoPlayer: ObservableObject {
    private var preview: AVAudioPlayer?
    func stop() { preview?.stop(); preview = nil }

    func play(_ label: String, mask: String = "Original", speed: Float = 1) {
        _ = start(label, mask: mask, speed: speed)
    }

    func start(_ label: String, mask: String, speed: Float = 1) -> Bool {
        stop()
        let notes: [Double]
        switch label {
        case "Ta-da": notes = [523.25, 659.25, 783.99]
        case "Boing": notes = [180, 360, 240]
        case "Pop": notes = [740]
        default: notes = [294, 440, 523, 392, 330, 294, 330]
        }
        let multiplier = pow(2.0, Double(DemoPreset(rawValue: mask)?.pitch ?? 0) / 1200)
        let rate = 22050
        let frames = rate / 6
        let length = notes.count * frames * 2
        var data = Data()
        func word<T: FixedWidthInteger>(_ x: T) {
            var number = x.littleEndian
            withUnsafeBytes(of: &number) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: "RIFF".utf8)
        word(UInt32(36 + length))
        data.append(contentsOf: "WAVEfmt ".utf8)
        word(UInt32(16)); word(UInt16(1)); word(UInt16(1)); word(UInt32(rate))
        word(UInt32(rate * 2)); word(UInt16(2)); word(UInt16(16))
        data.append(contentsOf: "data".utf8)
        word(UInt32(length))
        for note in notes {
            let step = Double.pi * 2 * note * multiplier / Double(rate)
            for i in 0..<frames {
                let fade = sin(Double.pi * Double(i) / Double(frames))
                word(Int16(4500 * fade * sin(step * Double(i))))
            }
        }
        preview = try? AVAudioPlayer(data: data)
        preview?.enableRate = true
        preview?.rate = speed
        guard preview?.play() == true else {
            stop()
            return false
        }
        return true
    }
}

struct DemoVoiceState {
    var interaction = VoiceRecordingInteraction()
    var duration: TimeInterval = 0
    var started: TimeInterval?
    var once = false
    var preset: DemoPreset = .original
    var speed: Float = 1

    var active: Bool { interaction.phase != .idle }
    var preview: Bool { interaction.phase == .preview }
    var elapsed: TimeInterval {
        guard let started else { return duration }
        return duration + max(0, ProcessInfo.processInfo.systemUptime - started)
    }

    mutating func begin(_ locked: Bool) {
        guard let id = interaction.begin(locked: locked), interaction.started(id) else { return }
        started = interaction.readyAt
    }
    mutating func move(_ x: Double, _ y: Double) {
        if interaction.move(x: x, y: y) == .cancel { discard() }
    }
    mutating func release(_ timing: VoiceRecordingTouchTiming) {
        switch interaction.release(touch: timing) {
        case .cancel: discard()
        case .finish: pause()
        default: break
        }
    }
    mutating func pause() {
        guard interaction.active else { return }
        duration = elapsed
        started = nil
        interaction.finish()
    }
    mutating func resume() {
        guard preview else { return }
        started = ProcessInfo.processInfo.systemUptime
        interaction.resume()
    }
    mutating func discard() {
        let preference = preset
        self = Self()
        preset = preference
    }

    var asset: DemoAsset {
        DemoAsset(kind: .voice, label: "Mensagem de voz", symbol: "waveform",
                  duration: max(1, Int(duration.rounded())), mask: preset.rawValue)
    }

    func levels(_ time: Double) -> [CGFloat] {
        let count = min(40, Int(time * 10) + 1)
        return (0..<count).map { CGFloat(abs(sin(Double($0) * 0.21 + time * 5))) }
    }
}

struct DemoVoiceOptions: View {
    @Binding var preset: DemoPreset
    let preview: Bool
    let player: DemoPlayer
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationView {
            XauXatSettingsList(isForm: true) {
                Section {
                    Picker("Máscara", selection: $preset) {
                        ForEach(DemoPreset.allCases, id: \.self) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.inline)
                    .accessibilityIdentifier("voice.note.preset")
                    if preview {
                        Button("Ouvir original") { player.play("Mensagem de voz") }
                        Button("Ouvir efeito") { player.play("Mensagem de voz", mask: preset.rawValue) }
                        Button("Descartar máscara") { preset = .original; player.stop() }
                    }
                } footer: {
                    Text("Teste com tons locais. Sem o modelo Stealth, ouves o original.")
                }
            }
            .navigationTitle("Efeitos de voz")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("OK") { dismiss() } } }
        }
        .navigationViewStyle(.stack)
        .onDisappear { player.stop() }
    }
}
