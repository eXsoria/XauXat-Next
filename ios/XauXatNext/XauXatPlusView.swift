// XauXat 0.0.1, 8d263036, UserSettings/SettingsView.swift. See ios/NOTICE.md and LICENSE.reference.
import SwiftUI

extension XauPlusAccess {
    var planName: String {
        if includedInBuild { return "Incluído" }
        if status == .checking { return "A verificar…" }
        return hasAccess ? "Plus" : "Free"
    }
}

@MainActor
struct XauXatPlusView: View {
    @ObservedObject var plus: XauXatPlusEntitlements
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scene
    @State private var confirming = false
    @State private var result: String?
    private var palette: XauXatPalette { XauXatPalette(scheme) }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                VStack(spacing: 12) {
                    Image("xauxat-mask")
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .foregroundStyle(palette.ivory)
                        .frame(width: 62)
                    .accessibilityHidden(true)

                    Text("XauXat Plus")
                        .font(.system(size: 28, weight: .bold))
                        .foregroundStyle(palette.ink)

                    Text("Mais privacidade. Mais controlo.")
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(palette.muted)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 30)
                .padding(.bottom, 30)

                XauXatSettingsCard(palette: palette) {
                    if let price = plus.displayPrice {
                        row("Plano mensal", "\(price) / mês")
                    } else {
                        row("Preço de referência", "2,99 € / mês")
                    }
                    separator
                    row("Estado", plus.access.includedInBuild ? "Incluído nesta versão" : plus.access.planName)
                        .accessibilityIdentifier("plus.plan")
                    separator
                    row("App Store", storeStatus)
                        .accessibilityIdentifier("plus.store")
                }
                Label("Cofres partilhados", systemImage: "person.2.fill")
                    .foregroundStyle(palette.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 6)
                    .padding(.top, 20)

                Group {
                    if plus.access.includedInBuild {
                        Text("O XauXat Plus está incluído automaticamente nesta versão.")
                    } else {
                        Text("A App Store fornece o preço local e verifica o acesso ao XauXat Plus.")
                    }
                    Text("Se o acesso ao Plus terminar, os teus dados e as proteções existentes ficam guardados.")
                }
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(palette.muted)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 6)
                .padding(.top, 12)

                Button { confirming = true } label: {
                    HStack(spacing: 8) {
                        if plus.isRestoring {
                            ProgressView()
                                .tint(palette.ink)
                        }

                        Text("Restaurar compras")
                            .font(.system(size: 15, weight: .semibold))
                    }
                    .foregroundStyle(palette.ink)
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
                }
                .padding(.top, 26)
                .buttonStyle(.plain)
                .disabled(plus.isRestoring || scene != .active)
                .accessibilityIdentifier("plus.restore")
                .alert("Restaurar compras?", isPresented: $confirming) {
                    Button("Cancelar", role: .cancel) {}
                    Button("Restaurar", action: restore)
                } message: {
                    Text("A App Store pode pedir autenticação para verificar as tuas compras anteriores. Esta ação não inicia uma subscrição.")
                }
                if let result {
                    Text(verbatim: result)
                        .font(.footnote).foregroundStyle(palette.muted)
                        .padding(.top, 12).multilineTextAlignment(.center)
                        .accessibilityIdentifier("plus.restore.result")
                }
            }
            .padding(.horizontal, 22).padding(.bottom, 32)
        }
        .background(palette.background.ignoresSafeArea())
        .privacySensitive()
        .navigationBarHidden(false)
        .navigationTitle("XauXat Plus")
        .navigationBarTitleDisplayMode(.inline)
        .task { await plus.loadPrice() }
    }

    private var separator: some View {
        Rectangle().fill(palette.line).frame(height: 1).padding(.leading, 18)
    }

    private func row(_ title: LocalizedStringKey, _ value: String) -> some View {
        HStack(spacing: 16) {
            Text(title)
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(palette.ink)

            Spacer(minLength: 12)

            Text(value)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(palette.muted)
                .multilineTextAlignment(.trailing)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 59)
        .accessibilityElement(children: .combine)
    }

    private var storeStatus: String {
        switch plus.access.status {
        case .checking: return "A verificar…"
        case .notPurchased: return "Sem subscrição ativa"
        case .unavailable: return "Indisponível"
        case .unverified: return "Não foi possível verificar"
        case let .expired(date): return "Expirou a \(date.formatted(date: .abbreviated, time: .omitted))"
        case .revoked: return "Revogada"
        case let .active(date, renew):
            guard let date, date > Date(), let renew else { return "Ativa" }
            let day = date.formatted(date: .abbreviated, time: .omitted)
            return renew ? "Ativa, renova a \(day)" : "Ativa até \(day), sem renovação"
        }
    }

    private func restore() {
        guard scene == .active, !plus.isRestoring else { return }
        result = nil
        Task { @MainActor in
            switch await plus.restore() {
            case .restored: result = "A App Store confirmou uma subscrição ativa."
            case .noneFound: result = "A App Store não encontrou uma subscrição ativa."
            case .unavailable: result = "Não foi possível confirmar a subscrição. Tenta novamente mais tarde."
            case .cancelled: break
            }
        }
    }
}
