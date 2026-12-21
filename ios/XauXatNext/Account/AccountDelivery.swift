// Adaptado de eXsoria/XauXat 141caa446, XauXatHomeView.swift.
// 2026-12-21 · Aviso de privacidade antes da escolha local. Ver ios/LICENSE.reference.
import SwiftUI

enum AccountDelivery: String, Identifiable {
    case off, instant, periodic
    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .off: return "Desativadas"
        case .instant: return "Imediatas"
        case .periodic: return "Periódicas"
        }
    }

    var detail: LocalizedStringKey {
        switch self {
        case .off: return "Abre o XauXat para ver as mensagens."
        case .instant: return "Recebe alertas assim que chegam mensagens."
        case .periodic: return "Verifica se existem mensagens a cada 20 minutos."
        }
    }
}

struct AccountDeliveryPicker: View {
    @Environment(\.colorScheme) private var scheme
    @State private var proposed: AccountDelivery?
    @Binding var selection: AccountDelivery?
    let onboarding: Bool

    private var modes: [AccountDelivery] {
        onboarding ? [.instant, .periodic, .off] : [.off, .instant, .periodic]
    }

    var body: some View {
        let palette = XauXatPalette(scheme)
        XauXatSettingsCard(palette: palette) {
            ForEach(modes) { mode in
                Button {
                    if mode == .off {
                        selection = .off
                    } else if mode != selection {
                        proposed = mode
                    }
                } label: {
                    XauXatSelectionRow(palette: palette, title: mode.title, subtitle: mode.detail,
                                       selected: selection == mode, showSeparator: modes.last != mode)
                }
                .accessibilityAddTraits(selection == mode ? .isSelected : [])
                .accessibilityIdentifier("delivery.\(mode.id)")
            }
        }
        .buttonStyle(.plain)
        .sheet(item: $proposed) { mode in
            NotificationNotice(mode: mode) { newMode in
                selection = newMode
                proposed = nil
            }
        }
    }
}

private struct NotificationNotice: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    let mode: AccountDelivery
    let choose: (AccountDelivery) -> Void

    private var points: [String] {
        [
            "O conteúdo das mensagens não é enviado à Apple em texto aberto.",
            "A entrega usa o serviço de notificações da Apple e um identificador deste dispositivo.",
            mode == .instant
                ? "O momento de cada alerta pode indicar quando recebes mensagens."
                : "As verificações periódicas reduzem os sinais sobre o momento em que recebes mensagens.",
            "Podes voltar a desativar as notificações nas Definições."
        ]
    }

    var body: some View {
        let palette = XauXatPalette(scheme)
        NavigationView {
            XauXatSettingsPage(spacing: 24) {
                Text("Antes de ativares as notificações")
                    .font(.system(size: 30, weight: .bold)).foregroundStyle(palette.ink)
                Text(mode == .instant ? "Os alertas mais rápidos expõem mais metadados." : "A verificação periódica pode atrasar os alertas.")
                    .font(.system(size: 17)).foregroundStyle(palette.muted)
                ForEach(Array(points.enumerated()), id: \.offset) { index, point in
                    HStack(alignment: .top, spacing: 14) {
                        Text("\(index + 1)").font(.custom("Courier", size: 13).weight(.bold))
                            .foregroundStyle(palette.muted).frame(width: 20)
                        Text(point).font(.system(size: 15)).foregroundStyle(palette.ink)
                    }
                }
                Text("Esta simulação não pede acesso ao iOS nem regista o dispositivo.")
                    .font(.custom("Courier", size: 12)).foregroundStyle(palette.muted)
                XauXatPrimaryButton(label: "Compreendo, simular autorização", enabled: true) { choose(mode) }
                    .accessibilityIdentifier("delivery.accept")
                Button("Simular recusa do iOS") { choose(.off) }
                    .foregroundStyle(palette.ink)
                    .accessibilityIdentifier("delivery.deny")
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Agora não") { dismiss() }
                        .accessibilityIdentifier("delivery.cancel")
                }
            }
        }
        .navigationViewStyle(.stack)
        .tint(palette.ink)
    }
}

struct AccountNotifications: View {
    let owner: UUID
    @Environment(\.colorScheme) private var scheme
    @ObservedObject private var account = AccountSession.shared

    var body: some View {
        let palette = XauXatPalette(scheme)
        XauXatSettingsPage(spacing: 0) {
            XauXatSectionTitle("ENTREGA", palette: palette)
            AccountDeliveryPicker(selection: Binding(
                get: { account.current.delivery },
                set: { if let mode = $0 { account.setDelivery(mode, for: owner) } }
            ), onboarding: false)
            XauXatSettingsFooter {
                Text("As notificações estão desativadas por predefinição. As opções imediata e periódica dependem do serviço da Apple.")
                Text("Sem registo de dispositivo nesta demonstração.")
            }
        }
        .navigationBarHidden(false)
        .navigationTitle("Notificações")
    }
}
