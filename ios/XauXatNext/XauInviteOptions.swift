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

struct XauInviteOptions: View {
    let available: Bool
    let create: (Int64?) -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var unavailable = false
    @State private var lifetime = XauInviteLifetime.never
    @State private var custom = Date().addingTimeInterval(86_400)

    private var palette: XauXatPalette { XauXatPalette(scheme) }
    private var surface: Color { scheme == .dark ? Color(white: 44 / 255) : .white }
    private var primary: Color { scheme == .dark ? .white : palette.ink }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            heading("VALIDADE DO CONVITE")
            card {
                HStack {
                    Text("Expira")
                    Spacer()
                    Picker("Expira", selection: $lifetime) {
                        ForEach(XauInviteLifetime.allCases, id: \.self) { choice in
                            Text(verbatim: choice.title).tag(choice)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .tint(primary)
                    .accessibilityIdentifier("invite.expiry")
                }
                .frame(minHeight: 50)
                if lifetime == .custom {
                    Divider()
                    DatePicker("Data de validade", selection: $custom, in: Date()...,
                               displayedComponents: [.date, .hourAndMinute])
                        .tint(primary)
                        .frame(minHeight: 50)
                        .accessibilityIdentifier("invite.customExpiry")
                }
            }
            if lifetime == .never {
                note("O convite permanece válido até ser usado ou revogado.")
            } else {
                note("O convite expira no fim do prazo. Aceita o pedido antes dessa hora.")
            }
            heading("PERMISSÕES DE CONTACTO")
            card {
                option("Mensagens", enabled: true)
                Divider()
                option("Chamadas de áudio", enabled: false)
            }
            note("Este convite permite trocar mensagens. As chamadas de áudio ainda não estão disponíveis.")
            card { option("Exigir código de convite", enabled: false) }
                .padding(.top, 17)
            heading("LIMITE DE USO")
            card {
                Stepper("Máximo de utilizações: 1", onIncrement: { unavailable = true },
                        onDecrement: { unavailable = true })
            }
            Button { create(lifetime.deadline(custom: custom)) } label: {
                Text("Criar convite")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(scheme == .dark ? palette.ivoryInk : Color.white)
                    .frame(maxWidth: .infinity, minHeight: 54)
                    .background(scheme == .dark ? palette.ivory : primary,
                                in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(!available)
            .opacity(available ? 1 : 0.5)
            .padding(.top, 24)
            .accessibilityIdentifier("invite.create")
        }
        .padding(.horizontal, 20)
        .foregroundStyle(primary)
        .xauUnavailable($unavailable)
    }

    private func option(_ title: LocalizedStringKey, enabled: Bool) -> some View {
        Toggle(title, isOn: Binding(get: { enabled }, set: { _ in unavailable = true }))
            .tint(Color(red: 222 / 255, green: 206 / 255, blue: 175 / 255))
            .frame(minHeight: 50)
    }

    private func heading(_ title: LocalizedStringKey) -> some View {
        note(title).padding(.top, 23)
    }

    private func note(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(palette.muted)
            .padding(.horizontal, 20)
            .padding(.top, 7)
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 0, content: content)
            .frame(minHeight: 50)
            .padding(.horizontal, 20)
            .background(surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.top, 7)
    }
}

// Adaptado de AddContactLearnMore.swift, © 2023 SimpleX Chat.
struct XauInviteHelp: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        XauXatSettingsList {
            Text("Código QR de convite")
                .font(.largeTitle.bold())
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
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, 12)
            .padding(.trailing, 16)
            .accessibilityLabel("Fechar")
            .accessibilityIdentifier("invite.info.close")
        }
    }
}
