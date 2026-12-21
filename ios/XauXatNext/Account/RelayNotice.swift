// XauXat 141caa446 · aviso visual do XauXatHomeView. Ver LICENSE.reference.
// 21-12-2026. Apenas para ensaiar os estados da referência sem tráfego.
import SwiftUI

struct XauXatRelayNotice: View {
    enum Level { case connecting, unstable }
    let level: Level
    let palette: XauXatPalette

    var body: some View {
        switch level {
        case .connecting:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                    .tint(palette.muted)
                Text("A ligar aos servidores de retransmissão…")
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(palette.muted)
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("xauxat.relayNotice.connecting")
        case .unstable:
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.ink)
                    .padding(.top, 1)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Ainda a ligar aos servidores de retransmissão")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.ink)
                    Text("As novas mensagens podem chegar com atraso. Mantém o XauXat aberto enquanto volta a ligar.")
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(
                palette.surface,
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("xauxat.relayNotice.unstable")
        }
    }
}
