// eXsoria/XauXat 8d263036 · LocalAuth/PasscodeEntry.swift · AGPL-3.0
//
//  PasscodeEntry.swift
//  SimpleX (iOS)
//
//  Created by Evgeny on 10/04/2023.
//  Copyright © 2023 SimpleX Chat. All rights reserved.
//
// Spec: spec/architecture.md

import SwiftUI

enum PasscodeEntryLayout {
    case portrait
    case landscape
}

struct XauXatPINKeypadSession {
    static let shufflePreferenceKey = "xauxat.shufflePINKeypad"
    static let standardOrder = [1, 2, 3, 4, 5, 6, 7, 8, 9, 0]

    private(set) var digits = Self.standardOrder
    private var fixed = false

    mutating func prepareShuffle() {
        guard !fixed else { return }
        repeat { digits.shuffle() } while digits == Self.standardOrder
        fixed = true
    }

    mutating func beginTyping() {
        fixed = true
    }
}

struct PasscodeEntry: View {
    @Environment(\.colorScheme) private var colorScheme
    private var palette: XauXatPalette { XauXatPalette(colorScheme) }
    var width: CGFloat
    var height: CGFloat
    @Binding var password: String
    var layout: PasscodeEntryLayout
    var expectedPasscodeLength: Int? = nil
    var showsIndicators = true
    var buttonsEnabled = true
    var cancel: (() -> Void)? = nil
    var digitOrder = XauXatPINKeypadSession.standardOrder

    var body: some View {
        VStack(spacing: 22) {
            if showsIndicators {
                PasscodeIndicators(passwordLength: password.count, expectedLength: expectedPasscodeLength)
            }

            switch layout {
            case .portrait:
                portraitKeypad
            case .landscape:
                landscapeKeypad
            }
        }
        .disabled(!buttonsEnabled)
    }

    private var portraitKeypad: some View {
        let keySize = min((width - 72) / 3, 78)
        return VStack(spacing: 15) {
            digitRow(keySize, startingAt: 0)
            digitRow(keySize, startingAt: 3)
            digitRow(keySize, startingAt: 6)
            HStack(spacing: 24) {
                cancelButton(keySize)
                digitButton(keySize, digitOrder[9])
                deleteButton(keySize)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var landscapeKeypad: some View {
        let keySize = min((height - 24) / 3, (width - 72) / 4, 64)
        return VStack(spacing: 10) {
            HStack(spacing: 18) {
                digitButton(keySize, digitOrder[0])
                digitButton(keySize, digitOrder[1])
                digitButton(keySize, digitOrder[2])
                clearButton(keySize)
            }
            HStack(spacing: 18) {
                digitButton(keySize, digitOrder[3])
                digitButton(keySize, digitOrder[4])
                digitButton(keySize, digitOrder[5])
                digitButton(keySize, digitOrder[9])
            }
            HStack(spacing: 18) {
                digitButton(keySize, digitOrder[6])
                digitButton(keySize, digitOrder[7])
                digitButton(keySize, digitOrder[8])
                deleteButton(keySize)
            }
        }
    }

    private func digitRow(_ size: CGFloat, startingAt index: Int) -> some View {
        HStack(spacing: 24) {
            digitButton(size, digitOrder[index])
            digitButton(size, digitOrder[index + 1])
            digitButton(size, digitOrder[index + 2])
        }
    }

    private func digitButton(_ size: CGFloat, _ digit: Int) -> some View {
        keypadButton(size: size, action: appendDigit(digit)) {
            Text(String(digit))
                .font(.system(size: min(size * 0.42, 34), weight: .regular, design: .rounded))
        }
        .accessibilityLabel(String(digit))
        .accessibilityIdentifier("profile.digit.\(digit)")
        .disabled(password.count >= 6)
    }

    private func cancelButton(_ size: CGFloat) -> some View {
        Button {
            cancel?()
        } label: {
            Text(cancel == nil ? "" : "Cancelar")
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .font(.system(size: 16, weight: .medium))
                .frame(width: size, height: size)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .foregroundColor(palette.ink)
        .disabled(cancel == nil)
        .accessibilityLabel("Cancelar introdução do PIN")
    }

    private func clearButton(_ size: CGFloat) -> some View {
        Button {
            password = ""
        } label: {
            Text(password.isEmpty ? "" : "Limpar")
                .font(.callout)
                .frame(width: size, height: size)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .foregroundColor(palette.ink)
        .disabled(password.isEmpty)
        .accessibilityLabel("Limpar PIN")
    }

    private func deleteButton(_ size: CGFloat) -> some View {
        Button {
            if !password.isEmpty { password.removeLast() }
        } label: {
            Image(systemName: "delete.backward")
                .font(.system(size: min(size * 0.3, 24), weight: .regular))
                .frame(width: size, height: size)
                .contentShape(Circle())
                .opacity(password.isEmpty ? 0 : 1)
        }
        .buttonStyle(.plain)
        .foregroundColor(palette.ink)
        .disabled(password.isEmpty)
        .accessibilityLabel("Apagar dígito")
    }

    private func keypadButton<Label: View>(size: CGFloat, action: @escaping () -> Void, @ViewBuilder label: () -> Label) -> some View {
        Button(action: action) {
            label()
                .foregroundColor(palette.ink)
                .frame(width: size, height: size)
                .background {
                    Circle()
                        .fill(palette.surface)
                }
                .contentShape(Circle())
        }
        .buttonStyle(XauXatKeypadButtonStyle())
    }

    private func appendDigit(_ digit: Int) -> () -> Void {
        {
            guard password.count < 6 else { return }
            password.append(String(digit))
        }
    }

}

private struct XauXatKeypadButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                Circle()
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.12 : 0))
            }
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}
