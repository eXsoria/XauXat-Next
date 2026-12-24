// Adapted from ActiveCallView of XauXat 370. See ios/NOTICE.md.
import SwiftUI

@MainActor
struct XauCallVoiceSettings: View {
    @ObservedObject var call: XauVoiceCall
    @ObservedObject private var plus = XauXatPlusEntitlements.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene

    private var effect: XauVoiceEffect { call.voice.effect }
    private func select(_ effect: XauVoiceEffect) {
        call.chooseVoice(.init(effect: effect, ambience: call.voice.ambience))
    }

    var body: some View {
        NavigationView {
            XauXatSettingsList(isForm: true) {
                if scene == .active, call.stage == .connected, call.view != nil {
                    Section {
                        Toggle("Stealth", isOn: Binding(
                            get: { effect.usesModel },
                            set: { select($0 ? .stealth : .natural) }
                        ))
                        .accessibilityIdentifier("call.stealth.enabled")
                    } footer: {
                        Text("O iPhone transforma a voz no dispositivo. Se o efeito falhar, a chamada termina para evitar transmitir a voz original.")
                    }
                    if plus.access.isAuthorized(for: .realTimeVoiceMasking) {
                        Section {
                            Toggle("Mascarar a minha voz", isOn: Binding(
                                get: { effect.pitch != nil }, set: { select($0 ? .veil : .natural) }
                            ))
                            .accessibilityIdentifier("call.voiceMask.enabled")
                        }
                        Section("Efeito de voz") {
                            ForEach(XauVoiceEffect.filters(plus: true).filter { !$0.usesModel }, id: \.rawValue) { option in
                                Button { select(option) } label: {
                                    HStack {
                                        Text(verbatim: option.name)
                                        Spacer()
                                        Image(systemName: effect == option ? "checkmark.circle.fill" : "circle")
                                    }
                                    .frame(minHeight: 44).contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("call.voicePreset.\(option.rawValue)")
                            }
                        }
                    } else {
                        NavigationLink { XauXatPlusView(plus: plus) } label: {
                            Label("Máscara de voz · XauXat Plus", systemImage: "lock")
                        }
                    }
                    Section {
                        Picker("Som de fundo", selection: Binding(
                            get: { call.voice.ambience },
                            set: { call.chooseVoice(.init(effect: effect, ambience: $0)) }
                        )) {
                            ForEach(XauVoiceAmbience.allCases, id: \.rawValue) { option in
                                Text(verbatim: option.title).tag(option)
                            }
                        }
                        .pickerStyle(.menu)
                        .accessibilityIdentifier("call.ambience")
                    } footer: {
                        Text("O contacto também ouve este som. A escolha só se aplica a esta chamada.")
                    }
                }
            }
            .navigationTitle("Máscara de voz")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("OK") { dismiss() } } }
        }
        .navigationViewStyle(.stack)
        .privacySensitive()
    }
}
