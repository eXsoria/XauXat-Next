// Adaptado do XauXat 141caa446 (build 368), apps/ios/Shared.
// 2026-12-21 · UI isolada para iOS. Ver ios/README.md e LICENSE.reference.

import SwiftUI

// XauXatHomeView.swift · a demonstração dispensa conta, PIN e notificações.
struct XauXatWelcomeView: View {
    @Environment(\.colorScheme) private var colorScheme
    @State private var showLocalThread = false
    @State private var showPairedThread = false
    let enter: () -> Void
    private var palette: XauXatPalette { XauXatPalette(colorScheme) }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                welcomeStep(geometry)
                    .frame(minHeight: geometry.size.height)
            }
        }
        .background(palette.background.ignoresSafeArea())
        .sheet(isPresented: $showLocalThread) { LocalThreadSheet() }
        .sheet(isPresented: $showPairedThread) { PairedThreadSheet() }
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
                XauXatPrimaryButton(label: "CONVERSA POR CONVITE", enabled: true, compactLabel: true) {
                    showPairedThread = true
                }
                .accessibilityIdentifier("paired.open")
                Divider()

                Text("DEMONSTRAÇÃO LOCAL")
                    .font(.system(size: 10, weight: .semibold, design: .default))
                    .tracking(1.2)
                    .foregroundStyle(palette.muted)

                XauXatPrimaryButton(label: "EXPLORAR O XAUXAT", enabled: true, compactLabel: true) {
                    enter()
                }
                .accessibilityIdentifier("enterDemo")

                Button {
                    showLocalThread = true
                } label: {
                    Label("Abrir ou criar conversa local", systemImage: "lock.bubble")
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: 44)
                }
                .foregroundStyle(palette.ink)
                .accessibilityIdentifier("direct.open")
            }
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 71)
    }
}
