// Adaptado de eXsoria/XauXat 141caa446, Shared/Views/XauXatHomeView.swift.
// 2026-12-21 · Percurso sem registo, permissões nem gravação do PIN. Ver ios/LICENSE.reference.
import SwiftUI

private enum XauXatOnboardingField: Hashable {
    case displayName
    case pin
}

struct XauXatWelcomeView: View {
    let enter: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @State private var step = 0
    @State private var displayName = ""
    @State private var pin = ""
    @State private var notificationMode: AccountDelivery?
    @Environment(\.scenePhase) private var phase
    @FocusState private var focusedField: XauXatOnboardingField?

    private var palette: XauXatPalette { XauXatPalette(colorScheme) }
    private var compactName: String { displayName.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var validName: Bool { AccountSession.validName(compactName) }
    private var validPIN: Bool { pin.count == 6 }

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                onboardingHeader

                ScrollView {
                    Group {
                        switch step {
                        case 0: welcomeStep(geometry)
                        case 1: nameStep(geometry)
                        case 2: pinStep(geometry)
                        default: notificationsStep(geometry)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: max(0, geometry.size.height - 58))
                }
                .id(step)
            }
            .frame(maxWidth: 440)
            .frame(maxWidth: .infinity)
        }
        .background(palette.background.ignoresSafeArea())
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("OK") { focusedField = nil }
            }
        }
        .onChange(of: phase) { phase in
            if phase == .background && step == 2 { pin = "" }
        }
    }

    private var onboardingHeader: some View {
        ZStack {
            HStack {
                if step > 0 {
                    Button {
                        focusedField = nil
                        if step >= 2 { pin = "" }
                        step -= 1
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.left")
                                .font(.system(size: 14, weight: .medium))
                            Text("Voltar")
                                .font(.system(size: 12, weight: .regular, design: .default))
                        }
                        .foregroundStyle(palette.muted)
                        .frame(minWidth: 82, minHeight: 44, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Voltar")
                } else {
                    Color.clear.frame(width: 82, height: 44)
                }

                Spacer()
            }

            HStack(spacing: 6) {
                ForEach(0..<4, id: \.self) { index in
                    Capsule(style: .continuous)
                        .fill(index == step ? palette.ink : palette.line)
                        .frame(width: index == step ? 18 : 5, height: 5)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Passo \(step + 1) de 4")
        }
        .frame(height: 58)
        .padding(.horizontal, 22)
    }

    private func welcomeStep(_ geometry: GeometryProxy) -> some View {
        let compact = geometry.size.height < 700

        return VStack(spacing: 0) {
            Spacer()
                .frame(height: compact ? 42 : 72)

            VStack(spacing: 14) {
                Image("xauxat-mask")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(colorScheme == .dark ? palette.ivory : palette.ink)
                    .frame(width: compact ? 96 : 112,
                           height: compact ? 76 : 88)
                    .accessibilityHidden(true)

                Text(verbatim: "xauxat")
                    .font(.custom("Courier", size: compact ? 24 : 27).weight(.bold))
                    .tracking(2.7)
                    .foregroundStyle(colorScheme == .dark ? palette.ivory : palette.ink)
                    .offset(x: 2)
                    .accessibilityLabel("XauXat")
            }
            .frame(maxWidth: .infinity, alignment: .center)

            Text("Este é o ***teu*** espaço.")
                .font(.system(size: compact ? 21 : 23, weight: .medium))
                .foregroundStyle(palette.ink)
                .padding(.top, compact ? 38 : 50)

            Text("Sem número de telefone.\nSem e-mail.\nSem identidade global.")
                .font(.system(size: compact ? 13 : 14, weight: .regular, design: .default))
                .lineSpacing(compact ? 7 : 9)
                .multilineTextAlignment(.center)
                .foregroundStyle(palette.muted)
                .padding(.top, compact ? 20 : 26)

            Spacer(minLength: 26)

            VStack(spacing: compact ? 14 : 16) {
                Text("DEMONSTRAÇÃO LOCAL")
                    .font(.system(size: 10, weight: .semibold, design: .default))
                    .tracking(1.2)
                    .foregroundStyle(palette.muted)

                XauXatPrimaryButton(label: "CONTINUAR EM PRIVADO", enabled: true, compactLabel: true) {
                    step = 1
                }
                .accessibilityIdentifier("onboarding.start")
                Button("Explorar com perfil de exemplo", action: enter)
                    .font(.subheadline)
                    .foregroundStyle(palette.ink)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("enterDemo")
            }
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 20)
    }

    private func nameStep(_ geometry: GeometryProxy) -> some View {
        let compact = geometry.size.height < 700

        return VStack(spacing: 0) {
            Spacer()
                .frame(height: compact ? 48 : 78)

            Text("Como queres que\n***te*** chamem?")
                .font(.system(size: compact ? 24 : 27, weight: .medium))
                .foregroundStyle(palette.ink)
                .multilineTextAlignment(.center)

            TextField("Nome a apresentar", text: $displayName)
                .textInputAutocapitalization(.words)
                .disableAutocorrection(true)
                .focused($focusedField, equals: .displayName)
                .accessibilityIdentifier("onboarding.name")
                .onAppear { focusedField = .displayName }
                .font(.system(size: 16, weight: .regular))
                .foregroundStyle(palette.ink)
                .tint(palette.ink)
                .padding(.horizontal, 18)
                .frame(height: compact ? 54 : 58)
                .background(
                    palette.surface.opacity(0.55),
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(
                            validName || displayName.isEmpty
                                ? palette.line
                                : palette.danger,
                            lineWidth: 1
                        )
                }
                .padding(.top, compact ? 30 : 38)
                .submitLabel(.continue)
                .onSubmit {
                    if validName {
                        advanceToPIN()
                    }
                }
                .accessibilityLabel("Nome a apresentar")

            Text(
                validName || displayName.isEmpty
                    ? String(localized: "Usa um nome de exemplo.\nPodes mudá-lo quando quiseres.")
                    : String(localized: "Usa um nome válido com até 50 caracteres.")
            )
                .font(.system(size: compact ? 12 : 13, weight: .regular))
                .lineSpacing(4)
                .multilineTextAlignment(.center)
                .foregroundStyle(
                    validName || displayName.isEmpty
                        ? palette.muted
                        : palette.danger
                )
                .padding(.top, compact ? 20 : 24)

            Spacer(minLength: 24)

            XauXatPrimaryButton(
                label: "Continuar",
                enabled: validName,
                action: advanceToPIN
            )
            .accessibilityIdentifier("onboarding.toPIN")
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 71)
    }

    private func pinStep(_ geometry: GeometryProxy) -> some View {
        let compact = geometry.size.height < 700

        return VStack(spacing: 0) {
            Text("Cria o ***teu*** PIN")
                .font(.system(size: compact ? 24 : 27, weight: .medium))
                .foregroundStyle(palette.ink)
                .padding(.top, compact ? 48 : 78)

            Text("Experimenta com **000000**.\nNão introduzas um PIN real.")
                .font(.system(size: compact ? 13 : 14, weight: .regular))
                .multilineTextAlignment(.center)
                .foregroundStyle(palette.muted)
                .padding(.top, compact ? 24 : 44)

            ZStack {
                HStack(spacing: compact ? 16 : 20) {
                    ForEach(0..<6, id: \.self) { index in
                        Circle()
                            .fill(index < pin.count ? palette.ivory : Color.clear)
                            .overlay {
                                Circle().stroke(palette.ivory, lineWidth: 1)
                            }
                            .frame(width: 21, height: 21)
                    }
                }
                .accessibilityHidden(true)

                SecureField("", text: Binding(get: { pin }, set: { pin = Self.onboardingPIN($0) }))
                    .keyboardType(.numberPad)
                    .focused($focusedField, equals: .pin)
                    .accessibilityIdentifier("onboarding.pin")
                    .onAppear { focusedField = .pin }
                    .foregroundColor(.clear)
                    .tint(.clear)
                    .frame(height: 44)
                    .accessibilityLabel("PIN de seis dígitos")
            }
            .contentShape(Rectangle())
            .onTapGesture { focusedField = .pin }
            .padding(.top, compact ? 29 : 61)

            VStack(spacing: 0) {
                Image(systemName: "lock")
                    .font(.system(size: 22, weight: .light))
                    .foregroundStyle(palette.ink)

                VStack(spacing: 5) {
                    Text("PIN de demonstração.")
                        .font(.system(size: compact ? 12 : 13, weight: .semibold))

                    Text("O código é descartado ao continuar.")
                        .font(.system(size: compact ? 12 : 13, weight: .regular))

                    Text("Este passo não ativa o bloqueio.")
                        .font(.system(size: compact ? 12 : 13, weight: .regular))
                }
                .multilineTextAlignment(.center)
                .foregroundStyle(palette.muted)
                .padding(.top, compact ? 10 : 14)
            }
            .padding(.top, compact ? 31 : 48)

            Spacer(minLength: 18)

            XauXatPrimaryButton(
                label: "Continuar",
                enabled: validPIN,
                action: advanceToNotifications
            )
            .accessibilityIdentifier("onboarding.toNotifications")
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 71)
        .onChange(of: pin) { value in
            if value.count == 6 { focusedField = nil }
        }
    }

    private static func onboardingPIN(_ input: String) -> String {
        // The unlock keypad emits ASCII even when the setup keyboard uses local digits.
        input.unicodeScalars.lazy.compactMap { scalar -> String? in
            guard scalar.properties.numericType == .decimal,
                  let digit = scalar.properties.numericValue else { return nil }
            return String(Int(digit))
        }.prefix(6).joined()
    }

    private func advanceToNotifications() {
        guard validName, validPIN else { return }
        focusedField = nil
        step = 3
    }


    private func advanceToPIN() {
        guard validName else { return }
        focusedField = nil
        step = 2
    }

    private func notificationsStep(_ geometry: GeometryProxy) -> some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Escolhe as notificações")
                    .font(.system(size: 27, weight: .bold))
                    .foregroundStyle(palette.ink)
                Text("Decide quando o XauXat te deve alertar para novas mensagens.")
                    .font(.system(size: 15))
                    .foregroundStyle(palette.muted)
            }
            .fixedSize(horizontal: false, vertical: true)
            AccountDeliveryPicker(selection: $notificationMode, onboarding: true)
            Text("Na demonstração, a escolha só vale nesta sessão. Não serão pedidas permissões nem enviadas notificações.")
                .font(.system(size: 13))
                .foregroundStyle(palette.muted)
            XauXatPrimaryButton(label: "Concluir", enabled: notificationMode != nil) {
                guard let mode = notificationMode, validName else { return }
                AccountSession.shared.finish(name: compactName, mode: mode, pin: pin)
                pin = ""
                enter()
            }
            .accessibilityIdentifier("onboarding.finish")
        }
        .padding(.horizontal, 22)
        .padding(.top, geometry.size.height < 700 ? 24 : 48)
        .padding(.bottom, 32)
    }
}
