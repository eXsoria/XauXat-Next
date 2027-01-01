// Adapted from eXsoria/XauXat 141caa446 (368), ComposeView,
// SendMessageView, NativeTextEditor and VoiceRecordingControls. See ios/NOTICE.md.
import SwiftUI
import AVFoundation

@MainActor
struct XauConversationComposer: View {
    @Binding var draft: String
    let focus: FocusState<Bool>.Binding
    let canSend: Bool
    let submit: () -> Void
    let unavailable: () -> Void
    var original: String?
    var cancelEdit: () -> Void = {}
    var reply: String?
    var replySession: UUID?
    var cancelReply: () -> Void = {}
    var timed: (() -> Void)?
    var startLive: (() -> Void)?
    var protectText: (() -> Void)?
    var writingLive = false
    var pulseLiveButton = false
    var expressions: XauExpressionScope?
    var transfers: XauFileTransfers?
    var sendExpression: ((XauPickedAttachment) async throws -> Void)? = nil
    var allowSounds = true
    var allowLargeDocuments = false
    var covering: (Bool) -> Void = { _ in }
    var pickAttachment: (([XauPickedAttachment]) -> Void)? = nil
    var sendVoice: ((XauPickedAttachment) async throws -> Void)? = nil
    var protectVoice: ((XauPickedAttachment) -> Bool)? = nil
    var supportsListenOnce = true
    var textOnly = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scene
    @StateObject private var voice = XauVoiceCapture()
    @AppStorage(XauVoiceEffect.enabledKey) private var maskEnabled = false
    @State private var voiceSettings = false
    @State private var voiceOptions = false
    @State private var attaching = false
    @State private var selection: XauAttachmentPicker.Request?
    @State private var pickerReply: UUID?
    @State private var voiceReply: UUID?
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var collection: XauXatExpressionLibrary?
    @State private var expressionKind = XauXatExpressionKind.sticker
    @State private var expressionProblem = false
    @State private var chosenSound: XauExpressionSound?

    private var canPick: Bool { original == nil && (reply == nil || replySession != nil) && pickAttachment != nil }

    private var covered: Bool {
        attaching || voiceOptions || selection != nil || voice.visible || voiceSettings || collection != nil || chosenSound != nil
    }

    private func showExpressions(_ kind: XauXatExpressionKind) {
        guard let expressions else { unavailable(); return }
        guard kind != .sound || allowSounds else { return }
        guard scene == .active, !voice.visible, !voiceSettings, selection == nil, chosenSound == nil else { return }
        focus.wrappedValue = false
        expressionKind = kind
        do {
            let library = try expressions.open()
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { collection = library }
        }
        catch { expressionProblem = true }
    }

    @ViewBuilder private var expressionTray: some View {
        if let library = collection {
            XauXatExpressionsView(library: library, kind: $expressionKind, allowSounds: allowSounds,
                                  send: canPick ? sendExpression : nil,
                                  close: { if collection === library { collection = nil } },
                                  choose: { sound in
                                      guard collection === library, scene == .active, canPick, allowSounds else { return }
                                      chosenSound = sound
                                      collection = nil
                                  })
                .safeAreaInset(edge: .bottom) {
                    if let transfers { XauTransferStatus(transfers: transfers) }
                }
        }
    }

    private func choose(_ source: XauAttachmentPicker.Source) {
        guard canPick else { unavailable(); return }
        guard selection == nil else { return }
        focus.wrappedValue = false
        collection = nil
        pickerReply = replySession
        selection = .init(source: source)
    }

    private var champagne: Color {
        scheme == .dark ? XauXatPalette(scheme).ivory : Color(red: 146 / 255, green: 113 / 255, blue: 65 / 255)
    }

    var body: some View {
        VStack(spacing: 0) {
            if let context = original ?? reply {
                HStack(spacing: 12) {
                    Image(systemName: original == nil ? "arrowshape.turn.up.left" : "pencil")
                        .foregroundColor(.secondary)
                    Text(verbatim: MessageFormatting.preview(context, truncated: true))
                        .lineLimit(3).frame(maxWidth: .infinity, alignment: .leading)
                    Button(action: original == nil ? cancelReply : cancelEdit) {
                        Image(systemName: "multiply").frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel(original == nil ? "Cancelar resposta" : "Cancelar edição")
                    .accessibilityIdentifier(original == nil ? "composer.cancelReply" : "composer.cancelEdit")
                    .disabled(voice.visible || chosenSound != nil || attaching)
                }
                .padding(.leading, 14)
                .padding(.trailing, 4)
                .frame(minHeight: 54)
                .background(Color(uiColor: .tertiarySystemBackground))
                Divider()
            }
            ZStack(alignment: .trailing) {
                if let chosenSound {
                    XauExpressionSoundComposer(sound: chosenSound, send: canPick && allowSounds ? sendExpression : nil,
                                               close: { self.chosenSound = nil })
                        .foregroundColor(champagne)
                } else {
                    controls.opacity(voice.visible ? 0 : 1)
                        .allowsHitTesting(!voice.visible)
                        .accessibilityHidden(voice.visible)
                }
                if voice.visible { voiceStatus }
                // Keep the touch surface in place while the composer changes
                // around it, so releasing a long press still reaches UIKit.
                if voice.gesture.active || (!voice.visible && canRecord) {
                    VoiceRecordingButton(
                        interaction: voice.gesture, color: champagne,
                        begin: startRecording,
                        move: { voice.move(x: $0, y: $1) },
                        release: { timing in
                            let offer = voice.gesture.phase == .holding && timing.isTap
                            voice.release(timing)
                            if offer && !voice.visible && voice.problem == nil && scene == .active {
                                voiceOptions = true
                            }
                        },
                        cancelTouch: { _ in
                            if voice.gesture.phase == .holding { voice.cancelSegment() }
                        }, pause: { voice.finish(send: false) }
                    ).padding(.trailing, 12)
                }
            }
            if collection != nil {
                Divider()
                expressionTray
                    .frame(height: verticalSizeClass == .compact ? 230 : 320)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .background(.regularMaterial)
        .disabled(selection != nil)
        .overlay {
            if let request = selection {
                XauAttachmentPicker(source: request.source, multiple: pickerReply == nil,
                                    largeDocuments: allowLargeDocuments) { files in
                    guard selection?.id == request.id else { return }
                    selection = nil
                    guard !files.isEmpty, canPick, pickerReply == replySession else { return }
                    pickAttachment?(files)
                }
                .id(request.id)
            }
        }
        .onChange(of: canPick) { if !$0 { selection = nil } }
        .confirmationDialog("Mensagem de voz", isPresented: $voiceOptions, titleVisibility: .visible) {
            Button("Gravar em mãos livres") { startRecording(true) }
            Button("Efeitos de voz", action: showEffects)
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Em mãos livres, toca em pausa para ouvir antes de enviar. Também podes manter o microfone premido e soltar para enviar.")
        }
        .sheet(isPresented: $voiceSettings, onDismiss: voice.updateEffect) { XauVoiceSettings() }
        .onChange(of: focus.wrappedValue) { if $0 { collection = nil } }
        .alert("Não foi possível abrir a coleção neste dispositivo.", isPresented: $expressionProblem) {
            Button("OK") {}
        }
        .onChange(of: expressions?.session) { _ in collection = nil; chosenSound = nil }
        .onChange(of: allowSounds) { allowed in
            if !allowed {
                if expressionKind == .sound { collection = nil }
                chosenSound = nil
            }
        }
        .onChange(of: replySession) { _ in
            selection = nil
            attaching = false
            voiceOptions = false
            collection = nil
            chosenSound = nil
        }
        .onChange(of: covered) { covering($0) }
        .onChange(of: scene) {
            if $0 != .active { voiceOptions = false; voice.discard(); collection = nil; chosenSound = nil }
            if $0 == .background { voiceSettings = false }
        }
        .onDisappear {
            if covered { covering(false) }
            voice.discard()
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { _ in
            voice.interrupted()
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { note in
            if (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt)
                == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue { voice.interrupted() }
        }
        .onChange(of: voice.submission) { ticket in
            guard let ticket, let clip = voice.clip else { return }
            guard voiceReply == replySession else {
                voice.complete(ticket, error: PairedFailure.refused)
                voice.problem = "A mensagem mudou. Escolhe a resposta e volta a gravar."
                return
            }
            guard let sendVoice else { voice.complete(ticket, error: PairedFailure.unavailable); return }
            Task { @MainActor in
                guard voice.submission == ticket else { return }
                do {
                    try await sendVoice(clip)
                    voice.complete(ticket, error: nil)
                } catch { voice.complete(ticket, error: error) }
            }
        }
        .alert("Mensagem de voz", isPresented: Binding(get: { voice.problem != nil },
                                                      set: { if !$0 { voice.problem = nil } })) {
            Button("OK") { voice.problem = nil }
        } message: { Text(verbatim: voice.problem ?? "") }
    }

    private func startRecording(_ locked: Bool) {
        guard canRecord, !voice.visible, !voiceSettings, scene == .active else { return }
        focus.wrappedValue = false
        voiceReply = replySession
        if !supportsListenOnce || voiceReply != nil { voice.listenOnce = false }
        voice.begin(locked: locked)
    }

    private var canRecord: Bool {
        !writingLive && draft.isEmpty && original == nil && (reply == nil || (replySession != nil && canPick)) &&
        sendVoice != nil && selection == nil && !attaching &&
        collection == nil && chosenSound == nil
    }

    @ViewBuilder private var voiceStatus: some View {
        if voice.gesture.active {
            VoiceRecordingStatus(interaction: voice.gesture, time: voice.elapsed, levels: voice.levels,
                                 color: champagne, deleteRecording: voice.discard,
                                 listenOnce: supportsListenOnce && voiceReply == nil ? $voice.listenOnce : nil)
                .padding(.leading, 14).padding(.trailing, 64)
        } else if voice.hasRecording {
            HStack(spacing: 2) {
                if voice.submission != nil {
                    ProgressView("A enviar…").frame(maxWidth: .infinity)
                } else {
                    Button(action: voice.discard) {
                        Image(systemName: "trash").frame(width: 42, height: 44)
                    }.accessibilityLabel("Apagar gravação")
                    if voice.processing {
                        ProgressView("A aplicar o efeito…").frame(maxWidth: .infinity)
                    } else if let clip = voice.clip {
                        XauVoicePlayer(data: clip.data, seconds: clip.duration ?? 1, speeds: false)
                    } else {
                        Text("Efeito indisponível").font(.caption).frame(maxWidth: .infinity)
                    }
                    effectsButton
                    if supportsListenOnce && voiceReply == nil {
                        XauListenOnceButton(enabled: $voice.listenOnce).disabled(voice.processing)
                    }
                    if !voice.processing && voice.elapsed + 0.3 < XauVoiceCapture.maximum {
                        Button {
                            // Let the preview release its player before activating the input.
                            voice.resumeAfterPreview()
                        } label: { Image(systemName: "mic.fill").frame(width: 40, height: 44) }
                        .accessibilityLabel("Retomar gravação")
                    }
                    Button(action: voice.requestSend) {
                        Image(systemName: "arrow.up.circle.fill").font(.title).frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Enviar mensagem de voz")
                    .accessibilityIdentifier("voice.send")
                    .contextMenu {
                        if let protectVoice, voiceReply == nil, !voice.listenOnce {
                            Button {
                                guard !voice.processing, voice.submission == nil, voiceReply == nil,
                                      let clip = voice.clip, clip.single == nil else { return }
                                if protectVoice(clip) { voice.discard() }
                            } label: { Label("Proteger com código", systemImage: "lock.fill") }
                            .accessibilityIdentifier("voice.protected")
                        }
                    }
                    .disabled(voice.processing)
                }
            }
            .padding(.horizontal, 12).buttonStyle(.plain).foregroundColor(champagne)
        }
    }

    private func showEffects() {
        guard sendVoice != nil else { unavailable(); return }
        guard !voice.gesture.active, !voice.processing, voice.submission == nil else { return }
        NotificationCenter.default.post(name: .xauVoiceWillRecord, object: nil)
        focus.wrappedValue = false
        voiceSettings = true
    }

    private var effectsButton: some View {
        Button(action: showEffects) {
            Image("xauxat-mask").renderingMode(.template).resizable().scaledToFit()
                .frame(width: 24, height: 24)
                .frame(width: 38, height: 44)
                .foregroundColor(maskEnabled ? champagne : .secondary.opacity(0.8))
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Efeitos de voz")
        .accessibilityValue(maskEnabled ? "Ativados" : "Desativados")
        .accessibilityIdentifier("composer.effects")
        .disabled(voice.processing)
    }

    private var controls: some View {
        HStack(alignment: .bottom) {
            if !textOnly && original == nil && !writingLive {
                Button { attaching = true } label: {
                    Image(systemName: "plus").font(.title2.weight(.medium))
                        .frame(width: 32, height: 44)
                        .contentShape(Rectangle())
                }
                .padding(.trailing, 3)
                .accessibilityLabel("Adicionar anexo")
                .accessibilityIdentifier("composer.attach")
                .confirmationDialog("Anexar", isPresented: $attaching, titleVisibility: .visible) {
                    if let startLive, reply == nil, draft.isEmpty {
                        Button("Enviar mensagem em direto", action: startLive)
                            .accessibilityIdentifier("composer.live")
                    }
                    Button("Autocolantes") { showExpressions(.sticker) }
                    if allowSounds {
                        Button("Sons") { showExpressions(.sound) }
                            .accessibilityIdentifier("composer.sounds")
                    }
                    if sendVoice != nil { Button("Efeitos de voz", action: showEffects) }
                    Button("Proteger conteúdo com código") {
                        guard original == nil, !writingLive, reply == nil, replySession == nil,
                              let protectText else { return }
                        focus.wrappedValue = false
                        protectText()
                    }
                    .disabled(protectText == nil || reply != nil || replySession != nil)
                    Button("Tirar fotografia") { choose(.camera) }
                    Button("Escolher da fototeca") { choose(.library) }
                    Button("Escolher vídeo") { choose(.video) }
                    Button("Colar imagem") { choose(.paste) }
                    Button("Escolher ficheiro") { choose(.document) }
                    Button("Cancelar", role: .cancel) {}
                }
            }

            HStack(alignment: .bottom, spacing: 4) {
                editor
                if !textOnly && draft.isEmpty && original == nil && !writingLive {
                    idleControls
                } else {
                    send
                }
            }
            .padding(.vertical, 4)
        }
        .buttonStyle(.plain)
        .foregroundColor(champagne)
        .padding(.horizontal, 12)
    }

    // ComposeView.swift · eXsoria/XauXat 8d263036
    @ViewBuilder private var expressionButtons: some View {
        HStack(spacing: 0) {
            if allowSounds {
                expressionButton(.sound, icon: "waveform", label: "Sons")
            }
            if expressions != nil {
                expressionButton(.sticker, icon: "face.smiling", label: "Autocolantes")
            }
        }
        .disabled(!canPick || expressions == nil)
    }

    private func expressionButton(_ kind: XauXatExpressionKind, icon: String, label: LocalizedStringKey) -> some View {
        Button {
            if collection != nil && expressionKind == kind {
                collection = nil
            } else {
                showExpressions(kind)
            }
        } label: {
            Image(systemName: icon).font(.body).frame(width: 36, height: 44)
        }
        .accessibilityLabel(Text(label))
        .accessibilityIdentifier(kind == .sound ? "composer.sounds" : "composer.stickers")
        .accessibilityAddTraits(collection != nil && expressionKind == kind ? .isSelected : [])
        .foregroundColor(champagne)
    }

    private var editor: some View {
        let outline = RoundedRectangle(cornerRadius: 21)
        return HStack(alignment: .bottom, spacing: 0) {
            messageInput
            if !textOnly && original == nil && !writingLive {
                expressionButtons
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44)
        .background(scheme == .dark ? XauXatPalette(scheme).background : Color.white, in: outline)
        .overlay(outline.strokeBorder(Color.secondary.opacity(0.35), lineWidth: 0.5).allowsHitTesting(false))
        .overlay {
            GeometryReader { area in
                if area.size.height > 100 && !draft.isEmpty {
                    Button { draft = "" } label: {
                        Image(systemName: "multiply.circle.fill")
                            .foregroundColor(Color(uiColor: .tertiaryLabel))
                            .padding(4)
                            .frame(width: 44, height: 44, alignment: .topTrailing)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Limpar mensagem")
                    .accessibilityIdentifier("composer.clear")
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        }
        .layoutPriority(1)
    }

    // SendMessageView and NativeTextEditor · eXsoria/XauXat 8d263036.
    private var messageInput: some View {
        NativeTextEditor(text: $draft, blocksInput: voice.visible)
            .fixedSize(horizontal: false, vertical: true)
            .layoutPriority(1)
            .focused(focus)
            .tint(champagne)
            .accessibilityLabel("Mensagem")
            .accessibilityIdentifier("composer")
    }

    @ViewBuilder private var idleControls: some View {
        if sendVoice != nil && replySession == nil { effectsButton }
        if UIImagePickerController.isSourceTypeAvailable(.camera), canPick {
            Button { choose(.camera) } label: {
                Image(systemName: "camera").font(.title3).frame(width: 40, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Câmara")
            .accessibilityIdentifier("composer.camera")
        }
        if canRecord || voice.visible {
            Color.clear.frame(width: 44, height: 44).allowsHitTesting(false).accessibilityHidden(true)
        } else {
            Button(action: unavailable) {
                Image(systemName: "mic.fill")
                    .font(.system(size: 21, weight: .medium))
                    .foregroundColor(Color(uiColor: .systemBackground))
                    .frame(width: 44, height: 44)
                    .background(champagne, in: Circle())
            }
            .accessibilityLabel("Gravar mensagem de voz")
            .accessibilityIdentifier("composer.voice")
        }
    }

    @ViewBuilder private var send: some View {
        if focus.wrappedValue {
            sendButton.keyboardShortcut(.return, modifiers: .command)
        } else {
            sendButton
        }
    }

    @ViewBuilder private var sendButton: some View {
        if original == nil, reply == nil, let timed {
            sendControl.accessibilityAction(named: Text("Mensagem temporária")) { timed() }
        } else {
            sendControl
        }
    }

    private var sendControl: some View {
        Button(action: submit) {
            Image(systemName: original == nil && !writingLive ? "arrow.up.circle.fill" : "checkmark.circle.fill")
                .resizable().modifier(XauLiveSendPulse(enabled: writingLive && pulseLiveButton))
                .frame(width: 31, height: 31)
                .padding([.bottom, .trailing], 4)
                .frame(minWidth: 44, minHeight: 44, alignment: .bottomTrailing)
                .contentShape(Rectangle())
        }
        .disabled(!canSend)
        .accessibilityLabel(writingLive ? "Concluir mensagem em direto" : (original == nil ? "Enviar mensagem" : "Guardar edição"))
        .accessibilityIdentifier("composer.send")
        .contextMenu {
            if original == nil && !writingLive {
                Button(action: startLive ?? unavailable) {
                    Label("Enviar mensagem em direto", systemImage: "bolt.fill")
                }
                .accessibilityIdentifier("composer.live.menu")
                if reply == nil, let timed {
                    Button(action: timed) {
                        Label("Mensagem temporária", systemImage: "stopwatch")
                    }
                    .accessibilityIdentifier("composer.timed")
                }
            }
        }
    }
}
