import SwiftUI

extension XauXatExpression {
    /// Keep a sticker's transparency in the sent PNG and its inline preview.
    /// Never put local item IDs, labels, or original filenames on the wire.
    @MainActor
    func attachment(data: Data) throws -> XauPickedAttachment {
        guard !data.isEmpty, data.count <= XauPickedAttachment.maxBytes else {
            throw XauXatExpressionError.invalidFile
        }
        switch kind {
        case .sound:
            guard (1...15).contains(duration) else { throw XauXatExpressionError.tooLong }
            return XauPickedAttachment(name: "sound_\(UUID().uuidString).m4a", kind: "voice",
                                       data: data, preview: nil, duration: duration)
        case .sticker:
            guard let image = UIImage(data: data) else { throw XauXatExpressionError.invalidFile }
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = false
            format.preferredRange = .standard
            for side: CGFloat in [128, 80, 48, 32] {
                let factor = min(1, side / max(image.size.width, image.size.height))
                let size = CGSize(width: max(1, (image.size.width * factor).rounded()),
                                  height: max(1, (image.size.height * factor).rounded()))
                let png = UIGraphicsImageRenderer(size: size, format: format).pngData { _ in
                    image.draw(in: CGRect(origin: .zero, size: size))
                }
                if png.count <= 6144 {
                    return XauPickedAttachment(name: "sticker_\(UUID().uuidString).png", kind: "image",
                                               data: data, preview: "data:image/png;base64," + png.base64EncodedString())
                }
            }
            throw XauXatExpressionError.invalidFile
        }
    }

    static func sendError(_ error: Error) -> String {
        if error is CancellationError { return "Envio cancelado." }
        switch error as? PairedFailure {
        case .network, .blocked: return "Não foi possível ligar ao servidor de ficheiros pelo Tor."
        case .uncertain: return "Volta a abrir a conversa e verifica o histórico antes de repetir."
        default: return "Não foi possível enviar o anexo. Tenta novamente mais tarde."
        }
    }
}

struct XauExpressionSound {
    let item: XauXatExpression
    let file: XauPickedAttachment
    let library: XauXatExpressionLibrary
}

/// A selection, separate from both the text draft and the microphone.
@MainActor
struct XauExpressionSoundComposer: View {
    let sound: XauExpressionSound
    let send: ((XauPickedAttachment) async throws -> Void)?
    let close: () -> Void
    @State private var sending = false
    @State private var problem: String?

    var body: some View {
        HStack(spacing: 4) {
            Button(action: close) { Image(systemName: "xmark").frame(width: 42, height: 44) }
                .accessibilityLabel("Cancelar som")
                .disabled(sending)
            if sending {
                ProgressView("A enviar…").frame(maxWidth: .infinity)
            } else {
                VStack(spacing: 0) {
                    Text(verbatim: sound.item.title).font(.caption).lineLimit(1)
                    XauVoicePlayer(data: sound.file.data, seconds: sound.item.duration, speeds: false)
                }
                Button(action: confirm) {
                    Image(systemName: "arrow.up.circle.fill").font(.title).frame(width: 44, height: 44)
                }
                .accessibilityLabel("Enviar som")
                .accessibilityIdentifier("expression.sendSound")
                .disabled(send == nil)
            }
        }
        .padding(.horizontal, 12).buttonStyle(.plain)
        .alert("Sons", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK") { problem = nil }
        } message: { Text(verbatim: problem ?? "") }
    }

    private func confirm() {
        guard !sending, let send else { return }
        sending = true
        Task { @MainActor in
            defer { sending = false }
            do {
                try await send(sound.file)
                try? sound.library.markUsed(sound.item)
                close()
            } catch { problem = XauXatExpression.sendError(error) }
        }
    }
}
