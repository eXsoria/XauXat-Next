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

    var body: some View {
        NavigationView {
            XauXatSettingsList(isForm: true) {
                Section {
                    Toggle("Máscara de voz", isOn: $enabled)
                        .accessibilityIdentifier("voice.note.enabled")
                    if enabled {
                        Menu {
                            ForEach(XauVoiceEffect.filters(plus: XauVoiceEffect.plus), id: \.rawValue) { option in
                                Button { preset = option.rawValue } label: {
                                    if preset == option.rawValue { Label(option.name, systemImage: "checkmark") }
                                    else { Text(verbatim: option.name) }
                                }
                            }
                        } label: {
                            row("Filtro de voz", XauVoiceEffect(rawValue: preset)?.name ?? "Indisponível")
                        }
                        .accessibilityIdentifier("voice.note.preset")
                        Menu {
                            ForEach(XauVoiceAmbience.allCases, id: \.rawValue) { option in
                                Button { background = option.rawValue } label: {
                                    if background == option.rawValue { Label(option.title, systemImage: "checkmark") }
                                    else { Text(verbatim: option.title) }
                                }
                            }
                        } label: {
                            row("Som de fundo", XauVoiceAmbience(rawValue: background)?.title ?? "Indisponível")
                        }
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

    private func row(_ title: String, _ description: String) -> some View {
        HStack {
            Text(verbatim: title).foregroundStyle(.primary)
            Spacer()
            Text(verbatim: description).foregroundStyle(.secondary)
            Image(systemName: "chevron.up.chevron.down").font(.caption)
        }
    }

    private var testSection: some View {
        Section {
            if sample.gesture.active {
                if sample.gesture.ready {
                    Button { sample.finish(send: false) } label: {
                        Label("Parar gravação · \(xauVoiceTime(Int(sample.elapsed)))", systemImage: "stop.circle")
                    }
                } else {
                    ProgressView("A preparar…")
                }
            } else if sample.hasRecording {
                if sample.processing { ProgressView("A aplicar o efeito…") }
                else if let clip = sample.clip {
                    XauVoicePlayer(data: clip.data, seconds: clip.duration ?? 1, speeds: false)
                }
                Button("Apagar gravação", role: .destructive, action: sample.discard)
            } else {
                Button { sample.begin(locked: true) } label: {
                    Label("Testar a voz", systemImage: "mic.fill")
                }
            }
            if let message = sample.problem { Text(verbatim: message).font(.footnote).foregroundStyle(.red) }
        } header: {
            Text("Experimentar")
        } footer: {
            Text("Esta gravação fica neste iPhone e é descartada ao sair.")
        }
    }
}
