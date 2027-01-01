// UI from eXsoria/XauXat 8d263036, Chat/ComposeMessage/ComposeView.swift and VoicePreview.swift. AGPL-3.0, see ios/NOTICE.md.
// Adapted from ComposeView.swift of XauXat 370 on 2026-12-23.
// See ios/NOTICE.md and LICENSE.reference.
import AVFoundation
import SwiftUI

extension XauVoiceEffect {
    static var plus: Bool { XauPlusAccess.current.isAuthorized(for: .advancedVoiceMasking) }

    static var current: Self {
        let defaults = UserDefaults.standard
        return selection(enabled: defaults.bool(forKey: enabledKey),
                         preset: defaults.string(forKey: presetKey) ?? Self.veil.rawValue,
                         background: defaults.string(forKey: backgroundKey) ?? "off",
                         plus: plus)
    }
}

@MainActor
struct XauVoiceSettings: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @AppStorage(XauVoiceEffect.enabledKey) private var enabled = false
    @AppStorage(XauVoiceEffect.presetKey) private var preset = XauVoiceEffect.veil.rawValue
    @AppStorage(XauVoiceEffect.backgroundKey) private var background = "off"
    @StateObject private var sample = XauVoiceCapture()

    private var effect: XauVoiceEffect {
        .selection(enabled: enabled, preset: preset, background: background, plus: XauVoiceEffect.plus)
    }

    private var voiceMaskGlyph: UIImage? {
        guard let mask = UIImage(named: "xauxat-mask"), mask.size.height > 0 else { return nil }
        let height = UIFont.preferredFont(forTextStyle: .body).capHeight
        let size = CGSize(width: height * mask.size.width / mask.size.height, height: height)
        let canvas = CGSize(width: size.width + height * 0.4, height: height)
        return UIGraphicsImageRenderer(size: canvas).image { _ in
            mask.draw(in: CGRect(origin: .zero, size: size))
        }.withRenderingMode(.alwaysTemplate)
    }

    var body: some View {
        NavigationView {
            XauXatSettingsList(isForm: true) {
                Section {
                    Toggle("Mascarar voz", isOn: $enabled)
                        .tint(XauXatPalette(.light).selectedTab)
                        .accessibilityIdentifier("voice.note.enabled")
                    if enabled {
                        Picker("Filtro de voz", selection: $preset) {
                            let options = XauVoiceEffect.filters(plus: XauVoiceEffect.plus)
                            if !options.contains(where: { $0.rawValue == preset }) {
                                Text("Indisponível").tag(preset)
                            }
                            ForEach(options, id: \.rawValue) { option in
                                Group {
                                    if option == .stealth, let mask = voiceMaskGlyph {
                                        Label { Text(verbatim: option.name) } icon: { Image(uiImage: mask) }
                                    } else {
                                        Text(verbatim: option.name)
                                    }
                                }
                                .tag(option.rawValue)
                            }
                        }
                        .pickerStyle(.menu)
                        .accessibilityIdentifier("voice.note.preset")
                        Picker("Som de fundo", selection: $background) {
                            if XauVoiceAmbience(rawValue: background) == nil {
                                Text("Indisponível").tag(background)
                            }
                            ForEach(XauVoiceAmbience.allCases, id: \.rawValue) { option in
                                Text(verbatim: option.title).tag(option.rawValue)
                            }
                        }
                        .pickerStyle(.menu)
                        .accessibilityIdentifier("voice.note.ambience")
                    }
                } footer: {
                    if effect == .unavailable {
                        Text("Escolhe um filtro e um som de fundo disponíveis para continuar.")
                    } else if effect.usesModel {
                        Text("O Stealth transforma a voz neste iPhone. Podes ouvir o resultado antes de enviar.")
                    }
                }
                .disabled(sample.gesture.active)
                if enabled && effect != .unavailable { testSection }
            }
            .navigationTitle("Efeitos de voz")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Concluído") { sample.discard(); dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
        .privacySensitive()
        .onChange(of: sample.elapsed) { elapsed in
            if elapsed >= 5, sample.gesture.ready { sample.finish(send: false) }
        }
        .onChange(of: effect) { _ in
            if !enabled || effect == .unavailable { sample.discard() }
            else { sample.updateEffect() }
        }
        .onChange(of: scene) { if $0 != .active { sample.discard() } }
        .onDisappear { sample.discard() }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { _ in
            sample.interrupted()
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { note in
            if (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt)
                == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue { sample.interrupted() }
        }
    }

    private var testSection: some View {
        Section {
            if sample.gesture.active {
                if sample.gesture.ready {
                    Button { sample.finish(send: false) } label: {
                        Label("Parar e ouvir", systemImage: "stop.circle.fill").foregroundColor(.red)
                    }
                    .accessibilityIdentifier("voice.test.finish")
                } else {
                    ProgressView("A preparar…")
                }
            } else if sample.hasRecording {
                if sample.processing { ProgressView("A aplicar o efeito…") }
                else if let clip = sample.clip {
                    XauVoicePlayer(data: clip.data, seconds: clip.duration ?? 1, speeds: false)
                }
                Button("Apagar gravação", role: .destructive, action: sample.discard)
            }
            if !sample.gesture.active {
                Button {
                    if sample.hasRecording { sample.discard() }
                    sample.begin(locked: true)
                } label: {
                    Label(sample.hasRecording ? "Gravar novamente" : "Gravar amostra", systemImage: "mic.fill")
                }
                .accessibilityIdentifier("voice.test.record")
                .disabled(sample.processing)
            }
            if let message = sample.problem { Text(verbatim: message).font(.footnote).foregroundStyle(.red) }
        } header: {
            Text("Testa a tua voz")
        } footer: {
            Text("Grava até 5 segundos para ouvires o filtro. A amostra fica neste dispositivo e é apagada ao sair.")
        }
    }
}
