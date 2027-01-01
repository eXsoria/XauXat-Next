// eXsoria/XauXat 8d263036 · LocalAuth/PasscodeView.swift · AGPL-3.0
//
//  PasscodeView.swift
//  SimpleX (iOS)
//
//  Created by Evgeny on 11/04/2023.
//  Copyright © 2023 SimpleX Chat. All rights reserved.
//
// Spec: spec/architecture.md

import SwiftUI


struct PasscodeView: View {
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(XauXatPINKeypadSession.shufflePreferenceKey) private var shufflePIN = false
    @State private var keypadSession = XauXatPINKeypadSession()
    private var palette: XauXatPalette { XauXatPalette(colorScheme) }
    @Binding var passcode: String
    let reason: String?
    let buttonsEnabled: Bool
    var biometrics: (() -> Void)?

    var title: LocalizedStringKey = "Introduz o teu PIN"
    var onCancel: (() -> Void)?
    var submitLabel: LocalizedStringKey = "Continuar"
    var submit: (() -> Void)?

    private func cancel() {
        passcode = ""
        onCancel?()
    }

    var body: some View {
        GeometryReader { geometry in
            if geometry.size.width < geometry.size.height * 2 / 3 {
                portraitLayout(geometry)
            } else {
                landscapeLayout(geometry)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.background.ignoresSafeArea())
        .task {
            guard shufflePIN, passcode.isEmpty,
                  XauXatPlusEntitlements.shared.hasAccess,
                  !Task.isCancelled, shufflePIN, passcode.isEmpty else { return }
            keypadSession.prepareShuffle()
        }
    }

    private var keypadPasscode: Binding<String> {
        Binding(get: { passcode }, set: { next in
            keypadSession.beginTyping()
            passcode = next
        })
    }

    private func portraitLayout(_ geometry: GeometryProxy) -> some View {
        VStack(spacing: 0) {
            heading
                .padding(.top, 32)

            passcodeIndicators
                .padding(.top, 30)

            Spacer(minLength: 28)

            PasscodeEntry(
                width: min(geometry.size.width - 40, 390),
                height: min(geometry.size.height * 0.52, 375),
                password: keypadPasscode,
                layout: .portrait,
                showsIndicators: false,
                buttonsEnabled: buttonsEnabled,
                cancel: cancel,
                digitOrder: keypadSession.digits
            )

            Spacer(minLength: 16)

            biometricAction
            if submit != nil {
                submitAction.padding(.bottom, 20)
            }
        }
        .padding(.horizontal, 20)
    }

    private func landscapeLayout(_ geometry: GeometryProxy) -> some View {
        HStack(spacing: 28) {
            VStack(spacing: 24) {
                heading
                passcodeIndicators
                if onCancel != nil {
                    HStack(spacing: 36) {
                        Button("Cancelar", action: cancel).disabled(!buttonsEnabled)
                        if submit != nil { submitAction }
                    }
                    .frame(minHeight: 44)
                } else {
                    biometricAction
                }
            }
            .frame(maxWidth: geometry.size.width * 0.34)

            PasscodeEntry(
                width: geometry.size.width * 0.58,
                height: geometry.size.height - 28,
                password: keypadPasscode,
                layout: .landscape,
                expectedPasscodeLength: nil,
                showsIndicators: false,
                buttonsEnabled: buttonsEnabled,
                digitOrder: keypadSession.digits
            )
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 14)
    }

    private var heading: some View {
        VStack(spacing: 8) {
            Text(title)
                .foregroundStyle(palette.ink)
                .font(.system(.title2, design: .rounded).weight(.semibold))
                .multilineTextAlignment(.center)
            if let reason, !reason.isEmpty {
                Text(reason)
                    .accessibilityIdentifier("profile.pinStatus")
                    .font(.subheadline)
                    .foregroundColor(palette.muted)
                    .multilineTextAlignment(.center)
            }
        }

    }

    private var passcodeIndicators: some View {
        PasscodeIndicators(passwordLength: passcode.count, expectedLength: 6)
    }

    @ViewBuilder private var biometricAction: some View {
        if let biometrics {
            Button("Usar \(DeviceBiometrics.label)", action: biometrics)
                .font(.body.weight(.semibold))
                .buttonStyle(.plain)
                .foregroundColor(palette.ink)
                .frame(minHeight: 44)
                .disabled(!buttonsEnabled)
                .accessibilityIdentifier("profile.biometric")
                .padding(.bottom, 20)
        }
    }

    private var submitAction: some View {
        Button(submitLabel) { submit?() }
            .font(.body.weight(.semibold))
            .buttonStyle(.plain)
            .foregroundColor(palette.ink)
            .frame(minHeight: 44)
            .disabled(passcode.count != 6 || !buttonsEnabled)
    }
}

struct PasscodeIndicators: View {
    let passwordLength: Int
    let expectedLength: Int?

    var body: some View {
        if indicatorCount <= 8 {
            HStack(spacing: 15) {
                ForEach(0..<indicatorCount, id: \.self) { index in
                    Circle()
                        .fill(index < passwordLength ? Color.primary : Color.clear)
                        .overlay {
                            Circle().stroke(Color.primary.opacity(0.7), lineWidth: 1.5)
                        }
                        .frame(width: 12, height: 12)
                }
            }
            .frame(height: 20)
            .accessibilityLabel("PIN")
            .accessibilityValue("\(passwordLength) digits entered")
        } else {
            Text(String(repeating: "●", count: passwordLength))
                .font(.system(.body, design: .rounded))
                .tracking(7)
                .frame(height: 20)
                .accessibilityLabel("PIN")
                .accessibilityValue("\(passwordLength) digits entered")
        }
    }

    private var indicatorCount: Int {
        max(expectedLength ?? max(passwordLength, 6), 4)
    }
}
