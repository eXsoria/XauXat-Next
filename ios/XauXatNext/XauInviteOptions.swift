// Adaptado do XauXat 141caa446, Shared/Views/NewChat/NewChatView.swift.
// The engine stores and checks the absolute deadline, even for an unwrapped QR.
import SwiftUI

enum XauInviteLifetime: CaseIterable, Hashable {
    case never, fifteenMinutes, oneHour, oneDay, sevenDays, custom

    var title: String {
        switch self {
        case .never: return "Nunca"
        case .fifteenMinutes: return "15 minutos"
        case .oneHour: return "1 hora"
        case .oneDay: return "24 horas"
        case .sevenDays: return "7 dias"
        case .custom: return "Data personalizada"
        }
    }

    func deadline(custom: Date, now: Date = Date()) -> Int64? {
        let date: Date
        switch self {
        case .never: return nil
        case .fifteenMinutes: date = now.addingTimeInterval(900)
        case .oneHour: date = now.addingTimeInterval(3600)
        case .oneDay: date = now.addingTimeInterval(86_400)
        case .sevenDays: date = now.addingTimeInterval(604_800)
        case .custom: date = custom
        }
        return Int64(date.timeIntervalSince1970)
    }
}

@MainActor
struct XauInviteOptions: View {
    let available: Bool
    let create: (Int64?, XauInviteGuard.Draft?, XauInvitePermissions) -> Void
    @EnvironmentObject private var profile: XauProfile
    @Environment(\.scenePhase) private var scene
    @ObservedObject private var plus = XauXatPlusEntitlements.shared
    @State private var requireCode = false
    @State private var messages = true
    @State private var calls = true
    @State private var draft: XauInviteGuard.Draft?
    @State private var failed = false

    init(available: Bool, create: @escaping (Int64?, XauInviteGuard.Draft?, XauInvitePermissions) -> Void) {
        self.available = available
        self.create = create
    }
    @Environment(\.colorScheme) private var scheme
    @State private var unavailable = false
    @State private var lifetime = XauInviteLifetime.never
    @State private var custom = Date().addingTimeInterval(86_400)

    private var canCreate: Bool {
        available && (!(requireCode || !messages || !calls) || plus.isAuthorized(for: .advancedContactInvites))
    }

    // inviteSetupView · NewChatView.swift, eXsoria/XauXat 8d263036, AGPL-3.0-only.
    // The parent owns the scroll view and the Next contact privacy controls.
    var body: some View {
        let surface = scheme == .dark
            ? Color(red: 44 / 255, green: 44 / 255, blue: 46 / 255)
            : Color.white

        let primary = scheme == .dark
            ? Color.white
            : Color(red: 23 / 255, green: 19 / 255, blue: 14 / 255)

        let secondary = scheme == .dark
            ? Color(red: 139 / 255, green: 135 / 255, blue: 127 / 255)
            : Color(red: 105 / 255, green: 97 / 255, blue: 88 / 255)

        let line = scheme == .dark
            ? Color.white.opacity(0.09)
            : Color.black.opacity(0.10)

        let champagne = Color(
            red: 222 / 255,
            green: 206 / 255,
            blue: 175 / 255
        )

        let ctaBackground = scheme == .dark
            ? champagne
            : Color(red: 23 / 255, green: 19 / 255, blue: 14 / 255)

        let ctaForeground = scheme == .dark
            ? Color(red: 23 / 255, green: 19 / 255, blue: 14 / 255)
            : Color.white

        return VStack(alignment: .leading, spacing: 0) {
            // MARK: Invite lifetime

            Text("VALIDADE DO CONVITE")
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(secondary)
                .padding(.horizontal, 40)

            VStack(spacing: 0) {
                // Outside a Form, a menu picker hides its label and shrinks to its value.
                HStack {
                    Text("Expira")
                        .foregroundStyle(primary)
                        .accessibilityHidden(true)
                    Spacer()
                    Picker("Expira", selection: $lifetime) {
                        ForEach(XauInviteLifetime.allCases, id: \.self) { lifetime in
                            Text(verbatim: lifetime.title).tag(lifetime)
                        }
                    }
                    .labelsHidden()
                    .accessibilityIdentifier("invite.expiry")
                    .tint(scheme == .dark ? champagne : primary)
                }
                .padding(.leading, 20)
                .padding(.trailing, 8)
                .frame(minHeight: 50)

                if lifetime == .custom {
                    Rectangle()
                        .fill(line)
                        .frame(height: 0.5)
                        .padding(.leading, 20)

                    DatePicker(
                        "Data de validade",
                        selection: $custom,
                        in: Date.now...,
                        displayedComponents: [.date, .hourAndMinute]
                    )
                    .accessibilityIdentifier("invite.customExpiry")
                    .foregroundStyle(primary)
                    .tint(scheme == .dark ? champagne : primary)
                    .padding(.horizontal, 20)
                    .frame(minHeight: 50)
                }
            }
            .background(
                surface,
                in: RoundedRectangle(
                    cornerRadius: 12,
                    style: .continuous
                )
            )
            .padding(.horizontal, 20)
            .padding(.top, 7)

            Group {
                if lifetime == .never {
                    Text("O convite permanece válido até ser usado ou revogado.")
                } else if lifetime == .custom {
                    Text("O convite expira na data escolhida. Aceita o pedido antes dessa hora.")
                } else {
                    Text("O convite expira no fim deste prazo. Aceita o pedido antes dessa hora.")
                }
            }
            .font(.system(size: 13))
            .foregroundStyle(secondary)
            .padding(.horizontal, 40)
            .padding(.top, 7)

            // MARK: Contact permissions

            Text("PERMISSÕES DE CONTACTO")
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(secondary)
                .padding(.horizontal, 40)
                .padding(.top, 30)

            VStack(spacing: 0) {
                Toggle("Mensagens", isOn: $messages)
                    .disabled(!calls || (messages && !plus.isAuthorized(for: .advancedContactInvites)))
                    .foregroundStyle(primary)
                    .tint(champagne)
                    .padding(.horizontal, 20)
                    .frame(minHeight: 50)

                Rectangle()
                    .fill(line)
                    .frame(height: 0.5)
                    .padding(.leading, 20)

                Toggle("Chamadas de áudio", isOn: $calls)
                    .disabled(!messages || (calls && !plus.isAuthorized(for: .advancedContactInvites)))
                    .foregroundStyle(primary)
                    .tint(champagne)
                    .padding(.horizontal, 20)
                    .frame(minHeight: 50)
            }
            .background(
                surface,
                in: RoundedRectangle(
                    cornerRadius: 12,
                    style: .continuous
                )
            )
            .padding(.horizontal, 20)
            .padding(.top, 7)

            Text("A escolha fica associada a este contacto. Outros clientes podem ignorar as permissões do convite.")
                .font(.system(size: 13))
                .foregroundStyle(secondary)
                .padding(.horizontal, 40)
                .padding(.top, 7)

            Toggle("Exigir código de convite", isOn: $requireCode)
                .foregroundStyle(primary)
                .tint(champagne)
                .padding(.horizontal, 20)
                .frame(minHeight: 50)
                .background(surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(.horizontal, 20)
                .padding(.top, 24)
                .disabled(!requireCode && !plus.isAuthorized(for: .advancedContactInvites))
                .accessibilityIdentifier("invite.code.require")
            if !plus.isAuthorized(for: .advancedContactInvites) {
                Text("O código e as permissões do convite requerem XauXat Plus.")
                    .font(.system(size: 13))
                    .foregroundStyle(secondary)
                    .padding(.horizontal, 40)
                    .padding(.top, 7)
            } else if requireCode {
                Text("Uma única utilização. Envia o código de 12 caracteres em separado da imagem QR. Quem tiver ambos pode aceitar o convite, mesmo sem Plus.")
                    .font(.system(size: 13))
                    .foregroundStyle(secondary)
                    .padding(.horizontal, 40)
                    .padding(.top, 7)
            }

            // MARK: Usage limit

            Text("LIMITE DE UTILIZAÇÕES")
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(secondary)
                .padding(.horizontal, 40)
                .padding(.top, 30)

            Stepper("Máximo de utilizações: 1", onIncrement: { unavailable = true },
                    onDecrement: { unavailable = true })
            .disabled(requireCode)
            .foregroundStyle(primary)
            .tint(scheme == .dark ? champagne : primary)
            .padding(.horizontal, 20)
            .frame(minHeight: 50)
            .background(
                surface,
                in: RoundedRectangle(
                    cornerRadius: 12,
                    style: .continuous
                )
            )
            .padding(.horizontal, 20)
            .padding(.top, 7)

            Text("O convite permite criar um contacto.")
            .font(.system(size: 13))
            .foregroundStyle(secondary)
            .padding(.horizontal, 40)
            .padding(.top, 7)

            // MARK: CTA

            Button {
                prepare()
            } label: {
                Text(
                    lifetime == .never
                        ? "Criar convite"
                        : "Criar convite com validade"
                )
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(ctaForeground)
                .frame(maxWidth: .infinity)
                .frame(height: 54)
                .background(
                    ctaBackground,
                    in: RoundedRectangle(
                        cornerRadius: 18,
                        style: .continuous
                    )
                )
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 20)
            .padding(.top, 34)
            .disabled(!canCreate)
            .opacity(canCreate ? 1 : 0.5)
            .accessibilityIdentifier("invite.create")
        }
        .padding(.top, 25)
        .xauUnavailable($unavailable)
        .alert(item: $draft) { value in
            Alert(title: Text("Código de convite"),
                  message: Text(verbatim: value.code + "\n\nGuarda este código antes de criar o QR. Partilha-o em separado."),
                  primaryButton: .default(Text("Guardei o código")) {
                      guard scene == .active, available, requireCode,
                            value.owner == profile.slotID, plus.isAuthorized(for: .advancedContactInvites) else { return }
                      guard let access = XauInvitePermissions.checked(messages: messages, calls: calls) else { return }
                      create(lifetime.deadline(custom: custom), value, access)
                  }, secondaryButton: .cancel(Text("Cancelar")))
        }
        .alert("Não foi possível gerar o código.", isPresented: $failed) {
            Button("OK", role: .cancel) {}
        }
        .onChange(of: scene) { if $0 != .active { draft = nil } }
        .onChange(of: profile.slotID) { _ in draft = nil }
        .onDisappear { draft = nil }
    }

    private func prepare() {
        guard scene == .active, available, let owner = profile.slotID else { return }
        if requireCode {
            guard plus.isAuthorized(for: .advancedContactInvites) else { return }
            do { draft = try XauInviteAccess.draft(owner: owner) }
            catch { failed = true }
        } else {
            guard let access = XauInvitePermissions.checked(messages: messages, calls: calls),
                  access == .both || plus.isAuthorized(for: .advancedContactInvites) else { return }
            create(lifetime.deadline(custom: custom), nil, access)
        }
    }

}

// Adaptado de AddContactLearnMore.swift, © 2023 SimpleX Chat.
// AddContactLearnMore.swift, eXsoria/XauXat 8d263036, AGPL-3.0-only.
struct XauInviteHelp: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        XauXatSettingsList {
            Text("Código QR de convite")
                .font(.largeTitle)
                .bold()
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical)
                .padding(.trailing, 44)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets())
            VStack(alignment: .leading, spacing: 18) {
                Text("Para se ligar a ti, o teu contacto pode ler o teu código QR com o XauXat.")
                Text("Podes partilhar a imagem do QR em privado ou mostrá-la numa videochamada. Para ler uma imagem guardada, escolhe-a na fototeca no ecrã do leitor de QR.")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // A clear grouped row still clips its bottom corners on iOS 26.
            .padding(.bottom, 28)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
        }
        .overlay(alignment: .topTrailing) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(
                        Color(
                            red: 222 / 255,
                            green: 206 / 255,
                            blue: 175 / 255
                        )
                    )
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, 12)
            .padding(.trailing, 16)
            .accessibilityLabel("Fechar")
            .accessibilityIdentifier("invite.info.close")
            .zIndex(100)
        }
    }
}
