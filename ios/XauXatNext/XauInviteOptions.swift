// Adaptado do XauXat 141caa446, Shared/Views/NewChat/NewChatView.swift.
// Só a criação normal usa o motor. As opções futuras nunca alteram o convite.
import SwiftUI

struct XauInviteOptions: View {
    let available: Bool
    let create: () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var unavailable = false

    private var palette: XauXatPalette { XauXatPalette(scheme) }
    private var surface: Color { scheme == .dark ? Color(white: 44 / 255) : .white }
    private var primary: Color { scheme == .dark ? .white : palette.ink }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            heading("VALIDADE DO CONVITE")
            card {
                Button { unavailable = true } label: {
                    HStack {
                        Text("Expira")
                        Spacer()
                        Text("Nunca")
                        Image(systemName: "chevron.up.chevron.down").font(.caption)
                    }
                    .contentShape(Rectangle())
                }
                .accessibilityIdentifier("invite.expiry")
            }
            note("O convite permanece válido até ser usado ou revogado.")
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
            Button(action: create) {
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
