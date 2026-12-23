// Adapted from eXsoria/XauXat 141caa446 (368), ComposeView,
// SendMessageView, NativeTextEditor and VoiceRecordingControls. See ios/NOTICE.md.
import SwiftUI

struct XauConversationComposer: View {
    @Binding var draft: String
    let focus: FocusState<Bool>.Binding
    let canSend: Bool
    let submit: () -> Void
    let unavailable: () -> Void
    var original: String?
    var cancelEdit: () -> Void = {}
    var reply: String?
    var cancelReply: () -> Void = {}
    var timed: (() -> Void)?
    var covering: (Bool) -> Void = { _ in }
    var pickAttachment: ((XauPickedAttachment) -> Void)? = nil
    @Environment(\.colorScheme) private var scheme
    @State private var attaching = false
    @State private var selection: XauAttachmentPicker.Request?

    private var canPick: Bool { original == nil && reply == nil && pickAttachment != nil }

    private func choose(_ source: XauAttachmentPicker.Source) {
        guard canPick else { unavailable(); return }
        guard selection == nil else { return }
        focus.wrappedValue = false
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
                    Text(verbatim: context).lineLimit(3).frame(maxWidth: .infinity, alignment: .leading)
                    Button(action: original == nil ? cancelReply : cancelEdit) {
                        Image(systemName: "multiply").frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel(original == nil ? "Cancelar resposta" : "Cancelar edição")
                    .accessibilityIdentifier(original == nil ? "composer.cancelReply" : "composer.cancelEdit")
                }
                .padding(.leading, 14)
                .padding(.trailing, 4)
                .frame(minHeight: 54)
                .background(Color(uiColor: .tertiarySystemBackground))
                Divider()
            }
            controls
        }
        .background(.regularMaterial)
        .disabled(selection != nil)
        .overlay {
            if let request = selection {
                XauAttachmentPicker(source: request.source) { attachment in
                    guard selection?.id == request.id else { return }
                    selection = nil
                    if let attachment, canPick { pickAttachment?(attachment) }
                }
                .id(request.id)
            }
        }
        .onChange(of: canPick) { if !$0 { selection = nil } }
        .onChange(of: attaching || selection != nil) { covering($0) }
        .onDisappear { if attaching || selection != nil { covering(false) } }
    }

    private var controls: some View {
        HStack(alignment: .bottom) {
            if original == nil {
                Button { attaching = true } label: {
                    Image(systemName: "plus").font(.title2.weight(.medium))
                        .frame(width: 32, height: 44)
                        .contentShape(Rectangle())
                }
                .padding(.trailing, 3)
                .accessibilityLabel("Adicionar anexo")
                .accessibilityIdentifier("composer.attach")
                .confirmationDialog("Anexar", isPresented: $attaching, titleVisibility: .visible) {
                    Button("Proteger conteúdo com código", action: unavailable)
                    Button("Autocolantes e sons", action: unavailable)
                    Button("Tirar fotografia") { choose(.camera) }
                    Button("Escolher da fototeca") { choose(.library) }
                    Button("Colar imagem") { choose(.paste) }
                    Button("Escolher ficheiro") { choose(.document) }
                    Button("Cancelar", role: .cancel) {}
                }
            }

            if draft.isEmpty && original == nil {
                Button(action: unavailable) {
                    Image("xauxat-mask").renderingMode(.template).resizable().scaledToFit()
                        .frame(width: 24, height: 24)
                        .frame(width: 38, height: 44)
                        .foregroundColor(.secondary.opacity(0.8))
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Efeitos de voz")
                .accessibilityIdentifier("composer.effects")
            }
            HStack(alignment: .bottom, spacing: 4) {
                editor
                if draft.isEmpty && original == nil {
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

    private var editor: some View {
        let outline = RoundedRectangle(cornerRadius: 21)
        return HStack(alignment: .bottom, spacing: 0) {
            messageInput
            if original == nil {
                Button(action: unavailable) {
                    Image(systemName: "waveform").font(.body).frame(width: 36, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Autocolantes de áudio")
                .accessibilityIdentifier("composer.sounds")
                Button(action: unavailable) {
                    Image(systemName: "face.smiling").font(.body).frame(width: 36, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Autocolantes")
                .accessibilityIdentifier("composer.stickers")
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

    // TextEditor scrolls internally. Only its sizing label is line-limited.
    // The invisible character gives a final empty paragraph its own line.
    private var messageInput: some View {
        Text(verbatim: draft + "\u{200B}")
            .font(.body)
            .lineLimit(12)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 44, maxHeight: 360)
            .fixedSize(horizontal: false, vertical: true)
            .hidden()
            .accessibilityHidden(true)
            // Only the hidden label requests its ideal height. This outer
            // frame accepts smaller keyboard/layout proposals before the
            // editor is overlaid, so scrolling stays inside the visible area.
            .frame(minHeight: 44)
            .overlay(alignment: .topLeading) {
                textEditor
                    .font(.body)
                    .focused(focus)
                    .accessibilityLabel("Mensagem")
                    .accessibilityIdentifier("composer")
                    .foregroundColor(.primary)
                    .tint(champagne)
                    .padding(.horizontal, 5)
                if draft.isEmpty {
                    Text("Mensagem")
                        .font(.body)
                        .foregroundColor(Color(uiColor: .placeholderText))
                        .lineLimit(1)
                        .padding(.leading, 10)
                        .padding(.top, 8)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }

    @ViewBuilder private var textEditor: some View {
        if #available(iOS 16, *) {
            TextEditor(text: $draft).scrollContentBackground(.hidden)
        } else {
            TextEditor(text: $draft)
        }
    }

    @ViewBuilder private var idleControls: some View {
        Button { choose(.camera) } label: {
            Image(systemName: "camera").font(.title3).frame(width: 40, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Câmara")
        .accessibilityIdentifier("composer.camera")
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
            Image(systemName: original == nil ? "arrow.up.circle.fill" : "checkmark.circle.fill")
                .resizable().frame(width: 29, height: 29)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .disabled(!canSend)
        .accessibilityLabel(original == nil ? "Enviar mensagem" : "Guardar edição")
        .accessibilityIdentifier("composer.send")
        .contextMenu {
            if original == nil {
                Button(action: unavailable) {
                    Label("Enviar mensagem em direto", systemImage: "bolt.fill")
                }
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
