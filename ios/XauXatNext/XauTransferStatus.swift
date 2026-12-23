import SwiftUI

@MainActor
struct XauTransferStatus: View {
    @ObservedObject var transfers: XauFileTransfers
    var pending: LocalizedStringKey?
    var showsCancel = true

    var body: some View {
        if let attempt = transfers.progress {
            VStack(spacing: 8) {
                HStack {
                    if attempt.fraction == nil {
                        ProgressView().controlSize(.small)
                    }
                    Text(verbatim: label(attempt))
                        .font(.subheadline)
                    Spacer()
                    if showsCancel && attempt.canCancel {
                        Button("Cancelar", role: .destructive) { transfers.cancel(attempt.id) }
                            .font(.subheadline.weight(.medium))
                            .accessibilityIdentifier("attachment.cancelTransfer")
                    }
                }
                if let fraction = attempt.fraction {
                    ProgressView(value: fraction)
                        .accessibilityLabel("Progresso da transferência")
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            .padding(.horizontal, 6)
            .accessibilityIdentifier("attachment.progress")
        } else if let pending {
            ProgressView(pending)
        }
    }

    private func label(_ attempt: AttachmentProgress) -> String {
        switch attempt.phase {
        case .preparing: return "A preparar…"
        case .cancelling: return "A cancelar…"
        case .committing: return "A finalizar…"
        case .transferring:
            let action = attempt.upload ? "A enviar" : "A receber"
            let count = attempt.report
            return count.total > 0 ? "\(action) · \(count.completed) de \(count.total)" : action + "…"
        }
    }
}
