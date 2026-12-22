// Adapted from eXsoria/XauXat 141caa446 (368), ComposeView,
// SendMessageView and VoiceRecordingControls. See ios/NOTICE.md.
import SwiftUI

struct XauConversationComposer: View {
    @Binding var draft: String
    let focus: FocusState<Bool>.Binding
    let canSend: Bool
    let submit: () -> Void
    let unavailable: () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var attaching = false

    private var champagne: Color {
        scheme == .dark ? XauXatPalette(scheme).ivory : Color(red: 146 / 255, green: 113 / 255, blue: 65 / 255)
    }

    var body: some View {
        HStack {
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
                Button("Tirar fotografia", action: unavailable)
                Button("Escolher da fototeca", action: unavailable)
                Button("Colar imagem", action: unavailable)
                Button("Escolher ficheiro", action: unavailable)
                Button("Cancelar", role: .cancel) {}
            }

            if draft.isEmpty {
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
                if draft.isEmpty {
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
        .background(.regularMaterial)
    }

    private var editor: some View {
        let outline = RoundedRectangle(cornerRadius: 21)
        return HStack(alignment: .bottom, spacing: 0) {
            TextField("Mensagem", text: $draft)
                .focused(focus)
                .submitLabel(.send)
                .onSubmit(submit)
                .accessibilityIdentifier("composer")
                .foregroundColor(.primary)
                .tint(champagne)
                .padding(.leading, 12)
                .frame(maxWidth: .infinity, minHeight: 44)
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
        .frame(maxWidth: .infinity, minHeight: 44)
        .background(scheme == .dark ? XauXatPalette(scheme).background : Color.white, in: outline)
        .overlay(outline.strokeBorder(Color.secondary.opacity(0.35), lineWidth: 0.5).allowsHitTesting(false))
        .layoutPriority(1)
    }

    @ViewBuilder private var idleControls: some View {
        Button(action: unavailable) {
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

    private var send: some View {
        Button(action: submit) {
            Image(systemName: "arrow.up.circle.fill")
                .resizable().frame(width: 29, height: 29)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .disabled(!canSend)
        .accessibilityLabel("Enviar mensagem")
        .accessibilityIdentifier("composer.send")
        .contextMenu {
            Button(action: unavailable) {
                Label("Enviar mensagem em direto", systemImage: "bolt.fill")
            }
            Button(action: unavailable) {
                Label("Mensagem temporária", systemImage: "stopwatch")
            }
        }
    }
}
