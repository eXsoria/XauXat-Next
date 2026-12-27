// IncomingCallView and ActiveCallView, XauXat 370. See ios/NOTICE.md.
import SwiftUI
import AudioToolbox

@MainActor
struct XauCallOverlay: View {
    @ObservedObject var calls: XauVoiceCalls
    /// The account on screen. A call of another one is never shown.
    let owner: UUID?
    @Environment(\.scenePhase) private var scene

    var body: some View {
        if let call = calls.current, call.owner == owner, scene == .active {
            XauAudioScreen(call: call, chat: call.chat)
                .id(call.id)
        }
    }
}

@MainActor
private struct XauAudioScreen: View {
    @ObservedObject var call: XauVoiceCall
    @ObservedObject var chat: PairedConversation
    @State private var settings = false
    @State private var masking = false
    @State private var alerted = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let snapshot = call.view {
                VStack(spacing: 18) {
                    Spacer(minLength: 12)
                    XauXatAvatar(placement: .details, image: snapshot.photo?.thumbnail)
                        .accessibilityHidden(true)
                    Text(verbatim: snapshot.contactName)
                        .font(.largeTitle.bold()).lineLimit(2).minimumScaleFactor(0.7)
                    status
                        .font(.title3)
                        .accessibilityIdentifier("call.status")
                    Spacer(minLength: 10)
                    detail
                        .font(.footnote)
                        .foregroundColor(Color.white.opacity(0.78))
                        .fixedSize(horizontal: false, vertical: true)
                    if call.stage == .connected || call.stage == .reconnecting {
                        maskButton(call.voice.effect.name, selected: call.voice != .original) {
                            masking = true
                        }
                        .disabled(call.stage != .connected)
                    } else if call.voice != .original {
                        Label(call.voice.effect.name, systemImage: "waveform")
                            .font(.footnote)
                    }
                    controls
                    Spacer(minLength: 14)
                }
                .padding(.horizontal, 22)
                .multilineTextAlignment(.center)
                .foregroundColor(.white)
            } else if call.audioOnly {
                // The conversation is closed: nothing of it is shown.
                VStack(spacing: 18) {
                    Spacer(minLength: 12)
                    Text("Chamada em curso")
                        .font(.largeTitle.bold()).lineLimit(2).minimumScaleFactor(0.7)
                    status
                        .font(.title3)
                        .accessibilityIdentifier("call.status")
                    Spacer(minLength: 10)
                    Text("A conversa volta a abrir quando a chamada terminar.")
                        .font(.footnote)
                        .foregroundColor(Color.white.opacity(0.78))
                        .fixedSize(horizontal: false, vertical: true)
                    controls
                    Spacer(minLength: 14)
                }
                .padding(.horizontal, 22)
                .multilineTextAlignment(.center)
                .foregroundColor(.white)
            } else {
                Button("Fechar", action: call.hangUp)
                    .foregroundColor(.white)
                    .onAppear { call.checkAccess() }
            }
        }
        .privacySensitive()
        .sheet(isPresented: $masking) {
            XauCallVoiceSettings(call: call)
        }
        .onChange(of: call.stage) { if $0 != .connected { masking = false } }
        .accessibilityElement(children: .contain)
        .onAppear {
            if !alerted, call.stage == .incoming, chat.mute == .audible {
                alerted = true
                AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
            }
        }
        .sheet(isPresented: $settings) {
            NavigationView {
                XauCallSettings(owner: call.owner)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Fechar") { settings = false }
                        }
                    }
            }.navigationViewStyle(.stack)
        }
    }

    @ViewBuilder private var status: some View {
        switch call.stage {
        case .confirming: Text("Iniciar chamada de áudio?")
        case .incoming: Text("Chamada de áudio recebida")
        case .preparing: Text("A preparar chamada…")
        case .ringing: Text("A chamar…")
        case .negotiating: Text("A estabelecer ligação…")
        case .reconnecting: Text("A voltar a ligar…")
        case .connected:
            if let start = call.connectedAt { Text(start, style: .timer).monospacedDigit() }
        case .missingRelays: Text("Configura um servidor de chamadas")
        case .error(let message): Text(verbatim: message)
        }
    }

    @ViewBuilder private var detail: some View {
        switch call.stage {
        case .connected:
            Label("Áudio cifrado por relay", systemImage: "lock.fill")
        case .confirming, .incoming, .missingRelays:
            Text("O áudio passa fora do Tor por um relay, que pode ver o teu endereço IP. As mensagens continuam pelo Tor. Mantém o XauXat aberto durante a chamada.")
        case .preparing, .ringing, .negotiating, .reconnecting:
            ProgressView().tint(.white)
        case .error: EmptyView()
        }
    }

    @ViewBuilder private var controls: some View {
        HStack(spacing: 26) {
            switch call.stage {
            case .incoming, .confirming:
                action(call.outgoing ? "Cancelar" : "Recusar", "phone.down.fill", .red, call.hangUp)
                action(call.outgoing ? "Ligar" : "Atender", "phone.fill", .green) { call.confirm() }
                maskButton("Stealth", selected: true, call.confirmMasked)
                    .accessibilityLabel(call.outgoing ? "Ligar com máscara de voz" : "Atender com máscara de voz")
                    .accessibilityIdentifier("call.stealth.answer")
            case .missingRelays:
                action("Fechar", "xmark", .red, call.hangUp)
                action("Definições", "gearshape.fill", .gray) { settings = true }
                action("Tentar", "phone.fill", .green) { call.confirm() }
            case .error:
                action("Fechar", "xmark", .gray, call.hangUp)
            default:
                action(call.muted ? "Ativar" : "Silenciar", call.muted ? "mic.slash.fill" : "mic.fill",
                       call.muted ? .orange : .gray, call.toggleMute)
                    .disabled(call.stage != .connected)
                action("Desligar", "phone.down.fill", .red, call.hangUp)
                action("Altifalante", call.speaker ? "speaker.wave.3.fill" : "speaker.fill",
                       call.speaker ? .blue : .gray, call.toggleSpeaker)
                    .disabled(call.stage != .connected)
            }
        }
    }

    private func maskButton(_ label: String, selected: Bool, _ tap: @escaping () -> Void) -> some View {
        Button(action: tap) {
            VStack(spacing: 8) {
                Image("xauxat-mask").renderingMode(.template).resizable().scaledToFit()
                    .padding(13).frame(width: 62, height: 62)
                    .foregroundStyle(selected ? Color.black : Color.white)
                    .background(selected ? Color(red: 0.87, green: 0.81, blue: 0.69) : .gray, in: Circle())
                Text(verbatim: label).font(.caption).lineLimit(1).minimumScaleFactor(0.7)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Máscara de voz")
        .accessibilityValue(Text(verbatim: label))
    }

    private func action(_ label: String, _ symbol: String, _ color: Color, _ tap: @escaping () -> Void) -> some View {
        Button(action: tap) {
            VStack(spacing: 8) {
                Image(systemName: symbol).font(.title2)
                    .frame(width: 62, height: 62).background(color, in: Circle())
                Text(verbatim: label).font(.caption).lineLimit(1).minimumScaleFactor(0.7)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: label))
    }
}
