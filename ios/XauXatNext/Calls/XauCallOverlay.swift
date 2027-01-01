// UI from eXsoria/XauXat 8d263036, Call/IncomingCallView.swift (Evgeny, SimpleX Chat 2022). AGPL-3.0, see ios/NOTICE.md.
// UI from eXsoria/XauXat 8d263036, Call/ActiveCallView.swift (Evgeny, SimpleX Chat 2022). AGPL-3.0, see ios/NOTICE.md.
// IncomingCallView and ActiveCallView, XauXat 370. See ios/NOTICE.md.
import SwiftUI
import AudioToolbox

@MainActor
struct XauCallOverlay: ViewModifier {
    @ObservedObject var calls: XauVoiceCalls
    /// The account on screen. A call of another one is never shown.
    let owner: UUID?
    @Environment(\.scenePhase) private var scene

    @State private var minimizedCall: UUID?

    func body(content: Content) -> some View {
        let expanded = calls.current != nil && minimizedCall != calls.current?.id
        content
            .accessibilityHidden(expanded)
            .allowsHitTesting(!expanded)
            .overlay(alignment: .top) {
                if let call = calls.current, call.owner == owner, scene == .active {
                    XauAudioScreen(call: call, chat: call.chat, minimized: $minimizedCall)
                        .id(call.id)
                }
            }
            .onChange(of: calls.current?.id) { _ in minimizedCall = nil }
            .onChange(of: scene) { if $0 != .active { minimizedCall = nil } }
    }
}

@MainActor
private struct XauAudioScreen: View {
    @ObservedObject var call: XauVoiceCall
    @ObservedObject var chat: PairedConversation
    @Binding var minimized: UUID?
    @Environment(\.sizeCategory) private var sizeCategory
    @State private var settings = false
    @State private var masking = false
    @State private var alerted = false

    var body: some View {
        Group {
            if minimized == call.id, call.view != nil {
                Button { minimized = nil } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "phone.fill")
                        status
                        Image(systemName: "chevron.up")
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                    .frame(minHeight: 44)
                    .background(Color(uiColor: .systemGreen), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Voltar à chamada")
                .accessibilityIdentifier("call.restore")
            } else if let snapshot = call.view {
                if call.stage == .incoming {
                    incomingCall(snapshot)
                } else {
                    activeCall(snapshot)
                }
            } else if call.audioOnly {
                // A suspended conversation never exposes a name or avatar.
                VStack(spacing: 18) {
                    Spacer()
                    Text("Chamada em curso").font(.largeTitle.weight(.semibold))
                    status.font(.title3).accessibilityIdentifier("call.status")
                    Spacer()
                    Text("A conversa volta a abrir quando a chamada terminar.")
                        .font(.footnote).foregroundColor(.white.opacity(0.78))
                    audioControls(compact: true, effects: false)
                        .padding(.bottom, 12)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .multilineTextAlignment(.center)
                .foregroundColor(.white)
                .background(Color.black.ignoresSafeArea())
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
        .onChange(of: call.stage) { stage in
            if stage != .connected { masking = false }
            if stage != .connected && stage != .reconnecting { minimized = nil }
        }
        .onChange(of: call.audioOnly) { if $0 { minimized = nil; masking = false } }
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

    private func incomingCall(_ invitation: PairedSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if sizeCategory.isAccessibilityCategory {
                VStack(alignment: .leading, spacing: 12) {
                    caller(invitation)
                    incomingActions
                }
            } else {
                HStack(spacing: 10) {
                    caller(invitation)
                    Spacer(minLength: 0)
                    incomingActions
                }
            }
            // The Next caller must still know the relay exception before answering.
            Text("O áudio passa fora do Tor por um relay, que pode ver o teu endereço IP. As mensagens continuam pelo Tor.")
                .font(.caption2)
                .foregroundColor(.white.opacity(0.82))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: 460)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 32, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 32, style: .continuous)
            .strokeBorder(.white.opacity(0.15), lineWidth: 1).allowsHitTesting(false))
        .environment(\.colorScheme, .dark)
        .privacySensitive()
        .shadow(color: .black.opacity(0.24), radius: 12, y: 5)
        .padding(.horizontal, 10)
        .padding(.top, 4)
        .gesture(DragGesture(minimumDistance: 24).onEnded { drag in
            if drag.translation.height < -24, abs(drag.translation.height) > abs(drag.translation.width) {
                minimized = call.id
            }
        })
        .accessibilityAction(named: Text("Minimizar chamada")) { minimized = call.id }
    }

    private func caller(_ invitation: PairedSnapshot) -> some View {
        HStack(spacing: 8) {
            XauXatAvatar(placement: .row, image: invitation.photo?.thumbnail)
                .scaleEffect(42.0 / 50.0)
                .frame(width: 42, height: 42)
                .background(Color(white: 0.24), in: Circle())
                .clipShape(Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Chamada de áudio recebida")
                    .font(.caption)
                    .foregroundColor(.white.opacity(0.72))
                    .accessibilityIdentifier("call.status")
                Text(verbatim: invitation.contactName)
                    .font(.body.weight(.semibold))
                    .foregroundColor(.white)
            }
            .lineLimit(sizeCategory.isAccessibilityCategory ? 2 : 1)
            .accessibilityElement(children: .combine)
        }
    }

    private var incomingActions: some View {
        HStack(spacing: 8) {
            incomingButton("Recusar", Image(systemName: "phone.down.fill"), Color(uiColor: .systemRed)) {
                guard call.stage == .incoming else { return }
                call.hangUp()
            }
            incomingButton("Atender", Image(systemName: "phone.fill"), Color(uiColor: .systemGreen)) {
                guard call.stage == .incoming else { return }
                _ = call.confirm()
            }
            incomingButton("Atender com máscara de voz", Image("xauxat-mask"),
                           Color(red: 0.87, green: 0.81, blue: 0.69), foreground: .black) {
                guard call.stage == .incoming else { return }
                call.confirmMasked()
            }
            .accessibilityIdentifier("call.stealth.answer")
        }
        .fixedSize()
    }

    private func incomingButton(_ text: LocalizedStringKey, _ image: Image, _ color: Color,
                            foreground: Color = .white, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            image
                .resizable()
                .renderingMode(.template)
                .scaledToFit()
                .frame(width: 21, height: 21)
                .foregroundColor(foreground)
                .frame(width: 44, height: 44)
                .background(color, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(text))
    }

    private func activeCall(_ snapshot: PairedSnapshot) -> some View {
        GeometryReader { proxy in
            let landscape = proxy.size.width > proxy.size.height && proxy.size.width >= 540
            let compact = proxy.size.height < 630 || sizeCategory.isAccessibilityCategory
            VStack(spacing: 0) {
                if call.stage == .connected || call.stage == .reconnecting {
                    Button { minimized = call.id } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 17, weight: .semibold))
                            .frame(width: 44, height: 44)
                            .background(.white.opacity(0.14), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Minimizar chamada")
                    .accessibilityIdentifier("call.minimize")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 18)
                    .padding(.top, 6)
                }
                if landscape {
                    HStack(spacing: 8) {
                        callerDetails(snapshot, compact: true)
                        controls(compact: true)
                            .frame(width: min(proxy.size.width * 0.53, 360))
                    }
                    .padding(.horizontal, 12)
                } else {
                    callerDetails(snapshot, compact: compact)
                    controls(compact: compact)
                        .padding(.bottom, compact ? 12 : 32)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .foregroundColor(.white)
        .background {
            ZStack {
                LinearGradient(colors: [Color(red: 0.22, green: 0.30, blue: 0.39),
                                        Color(red: 0.07, green: 0.09, blue: 0.13)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                if let portrait = snapshot.photo?.thumbnail {
                    GeometryReader { proxy in
                        Image(decorative: portrait, scale: 1).resizable().scaledToFill()
                            .frame(width: proxy.size.width, height: proxy.size.height)
                            .clipped().blur(radius: 56).opacity(0.28)
                    }
                }
                LinearGradient(colors: [.black.opacity(0.12), .black.opacity(0.5)],
                               startPoint: .top, endPoint: .bottom)
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func callerDetails(_ snapshot: PairedSnapshot, compact: Bool) -> some View {
        GeometryReader { space in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: compact ? 8 : 14) {
                    if space.size.height > 200 && !sizeCategory.isAccessibilityCategory {
                        let size = compact ? 76 : min(148, space.size.height * 0.32)
                        XauXatAvatar(placement: .details, image: snapshot.photo?.thumbnail)
                            .scaleEffect(size / 192)
                            .frame(width: size, height: size)
                            .clipShape(Circle())
                            .overlay(Circle().strokeBorder(.white.opacity(0.16), lineWidth: 1))
                            .shadow(color: .black.opacity(0.18), radius: 16, y: 6)
                            .accessibilityHidden(true)
                    }
                    VStack(spacing: 8) {
                        Text(verbatim: snapshot.contactName)
                            .font(.largeTitle.weight(.semibold))
                            .lineLimit(2)
                            .minimumScaleFactor(0.7)
                        status.font(.title3).foregroundColor(.white.opacity(0.92))
                            .accessibilityIdentifier("call.status")
                        detail.font(.footnote.weight(.medium))
                            .foregroundColor(.white.opacity(0.78))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, minHeight: space.size.height)
            }
        }
    }

    private func audioControls(compact: Bool, effects: Bool = true) -> some View {
        VStack(spacing: compact ? 14 : 34) {
            HStack(alignment: .top, spacing: 0) {
                labeledControl("Silenciar") {
                    callButton(Image(systemName: "mic.slash.fill"), controlFill(call.muted), padding: 19,
                               selected: call.muted, call.toggleMute)
                        .accessibilityLabel(call.muted ? "Ativar" : "Silenciar")
                        .accessibilityAddTraits(call.muted ? .isSelected : [])
                }
                if effects {
                    let modified = call.voice != .original
                    labeledControl("Efeitos") {
                        callButton(Image("xauxat-mask"), controlFill(modified), padding: 16,
                                   selected: modified) { masking = true }
                            .accessibilityLabel("Efeitos de áudio")
                            .accessibilityValue(Text(verbatim: call.voice.effect.name))
                            .accessibilityAddTraits(modified ? .isSelected : [])
                    }
                }
                labeledControl("Altifalante") {
                    callButton(Image(systemName: "speaker.wave.2.fill"), controlFill(call.speaker), padding: 17,
                               selected: call.speaker, call.toggleSpeaker)
                        .accessibilityLabel("Altifalante")
                        .accessibilityAddTraits(call.speaker ? .isSelected : [])
                }
            }
            .disabled(call.stage != .connected)
            .frame(maxWidth: 362)
            callButton(Image(systemName: "phone.down.fill"), Color(uiColor: .systemRed), padding: 18,
                       diameter: 76, call.hangUp)
                .accessibilityLabel("Desligar")
        }
        .padding(.horizontal, 12)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func labeledControl<Control: View>(_ label: LocalizedStringKey,
                                              @ViewBuilder control: () -> Control) -> some View {
        VStack(spacing: 8) {
            control()
            Text(label)
                .font(.subheadline.weight(.medium))
                .lineLimit(2)
                .minimumScaleFactor(0.75)
                .multilineTextAlignment(.center)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity)
    }

    private func controlFill(_ selected: Bool) -> Color {
        selected ? .white : .white.opacity(0.18)
    }

    private func callButton(_ image: Image, _ background: Color, padding: CGFloat,
                            diameter: CGFloat = 68, selected: Bool = false,
                            _ perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            image.renderingMode(.template).resizable().scaledToFit()
                .padding(padding)
                .frame(width: diameter, height: diameter)
                .foregroundColor(selected ? .black : .white)
                .background(background, in: Circle())
                .overlay(Circle().strokeBorder(.white.opacity(0.12), lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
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

    @ViewBuilder private func controls(compact: Bool) -> some View {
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
                audioControls(compact: compact)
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
