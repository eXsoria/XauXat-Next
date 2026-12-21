// XauXat 141caa446 · adaptação local de ConversationAccess e do teclado dos cofres.
// 21-12-2026. Apenas simula os passos no perfil de exemplo. Ver LICENSE.reference.
import SwiftUI

struct DemoPIN: View {
    @Binding var access: DemoAccess
    let scope: DemoAccess.Scope
    let title: String
    var titleIsName = false
    var change = false
    var lockScreen = false
    var approving: UUID? = nil
    var special: (DemoAccess.Result) -> Void = { _ in }
    let complete: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var entered = ""
    @State private var first: String?
    @State private var error = ""
    @State private var verified = false
    @State private var manual = false

    private var palette: XauXatPalette { XauXatPalette(scheme) }
    // An approval is always a challenge. It must never create a new PIN, even
    // when the setting changes while the sheet is already onscreen.
    private var creating: Bool { approving == nil && (!access.has(scope) || (change && verified)) }
    private var prompt: LocalizedStringKey {
        if !creating { return "Introduz o PIN" }
        return first == nil ? "Cria um PIN de exemplo" : "Confirma o PIN"
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                if !lockScreen { Button("Cancelar") { dismiss() } }
                Spacer()
                Image(systemName: "lock.fill")
            }
            .padding(.horizontal, 22)
            Spacer(minLength: 0)
            (titleIsName ? Text(verbatim: title) : Text(LocalizedStringKey(title))).font(.headline)
            if scope == .archive && creating && !manual && access.has(.app) {
                XauXatSettingsCard(palette: palette) {
                    Button {
                        access.linkArchive()
                        finish()
                    } label: {
                        XauXatSettingsRow(palette: palette, symbol: "lock", title: "Usar PIN da aplicação")
                    }.accessibilityIdentifier("xauxat.archive.useAppPIN")
                    Button { manual = true } label: {
                        XauXatSettingsRow(palette: palette, symbol: "number", title: "Definir PIN manualmente", showSeparator: false)
                    }.accessibilityIdentifier("xauxat.archive.manualPIN")
                }.padding(.horizontal, 22)
            } else {
                Text(prompt).font(.subheadline)
                HStack(spacing: 15) {
                    ForEach(0..<6, id: \.self) { position in
                        Circle().fill(position < entered.count ? palette.ink : palette.raised)
                            .frame(width: 14, height: 14)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("PIN, \(entered.count) de 6 dígitos")
                Text(error).font(.footnote).foregroundStyle(palette.danger)
                    .multilineTextAlignment(.center).frame(minHeight: 20)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 6) {
                    ForEach(1...12, id: \.self) { key in
                        if key == 10 {
                            Color.clear.frame(height: 44)
                        } else if key == 12 {
                            Button { if !entered.isEmpty { entered.removeLast() } } label: {
                                Image(systemName: "delete.left").frame(width: 64, height: 48)
                            }.accessibilityLabel("Apagar dígito")
                        } else {
                            let digit = key == 11 ? 0 : key
                            Button { type(digit) } label: {
                                Text(String(digit)).font(.title2)
                                    .frame(width: 64, height: 48).background(palette.surface, in: Capsule())
                            }.accessibilityIdentifier("pin.\(digit)")
                        }
                    }
                }.frame(maxWidth: 300)
            }
            Spacer(minLength: 0)
            Text("Demonstração sem proteção real. Usa um código fictício de seis dígitos. Três erros bloqueiam o acesso durante uma hora nesta sessão.")
                .font(.footnote).foregroundStyle(palette.muted)
                .multilineTextAlignment(.center).padding(.horizontal, 24)
        }
        .padding(.vertical, 16)
        .buttonStyle(.plain)
        .foregroundStyle(palette.ink)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.background.ignoresSafeArea())
        .interactiveDismissDisabled(lockScreen)
    }

    private func finish() {
        if !lockScreen { dismiss() }
        complete()
    }

    private func type(_ digit: Int) {
        guard approving == nil || access.has(scope) else { dismiss(); return }
        error = ""
        entered += String(digit)
        guard entered.count == 6 else { return }
        let value = entered
        entered = ""
        if creating {
            guard let initial = first else { first = value; return }
            first = nil
            guard initial == value else { error = "Os códigos não coincidem."; return }
            guard access.set(value, for: scope) else { error = "Escolhe outro código."; return }
            finish()
            return
        }
        switch access.check(value, for: scope, atLockScreen: lockScreen, approving: approving) {
        case .ok:
            if change { verified = true } else { finish() }
        case .retry(let remaining):
            error = "PIN incorreto. Tentativas restantes: \(remaining)."
        case .suspended:
            error = "Acesso temporariamente bloqueado."
        case .duress: special(.duress)
        case .decoy: special(.decoy)
        }
    }
}
