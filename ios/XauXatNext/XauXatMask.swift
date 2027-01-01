// Adaptado do XauXat 141caa446 (build 368), apps/ios/Shared.
// 2026-12-21 · UI isolada para iOS. Ver ios/README.md e LICENSE.reference.

import SwiftUI

// ContentView.swift · Created by Evgeny Poberezkin on 17/01/2022.
// Apenas a vista da máscara acrescentada no XauXat.
// ContentView.swift · 8d263036
struct XauXatMask: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let accent: Color
    let eyeColor: Color
    var compact = false
    // Drawn width of the mask, when it is neither the opening nor the compact size.
    var width: CGFloat?

    @State private var gazeX: CGFloat = 0
    @State private var gazeY: CGFloat = 0
    @State private var blinking = false

    var body: some View {
        let scale: CGFloat = width.map { $0 / 132 } ?? (compact ? 0.30 : 1)
        let animate = scenePhase == .active && !reduceMotion
        ZStack {
            // Os olhos são desenhados primeiro para ficarem
            // fisicamente atrás da máscara.
            HStack(spacing: 39) {
                // Olho do lado esquerdo do ecrã.
                eye
                    .offset(
                        x: adjustedLeftEyeX,
                        y: gazeY
                    )

                // Olho do lado direito do ecrã.
                // Movimento para dentro ligeiramente limitado
                // para acompanhar melhor a abertura da máscara.
                eye
                    .offset(
                        x: adjustedRightEyeX,
                        y: gazeY
                    )
            }
            .offset(y: -2)

            // A máscara fica à frente dos olhos.
            Image("xauxat-mask")
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .foregroundStyle(accent)
                .frame(width: 132, height: 104)
        }
        .frame(width: 150, height: 116)
        .scaleEffect(scale)
        .frame(width: 150 * scale, height: 116 * scale)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
        .task(id: animate) {
            await animateEyes(enabled: animate)
        }
    }

    private var eye: some View {
        Capsule()
            .fill(eyeColor)
            .frame(
                width: 9,
                height: blinking ? 2 : 9
            )
    }

    // As aberturas da máscara não são caixas horizontais perfeitas.
    // Ajustamos ligeiramente cada pupila para evitar o efeito estrábico.
    private var adjustedLeftEyeX: CGFloat {
        if gazeX > 0 {
            // Quando olha para a direita, este olho aproxima-se do nariz.
            // Reduzimos ligeiramente esse movimento.
            return gazeX * 0.72
        }

        return gazeX
    }

    private var adjustedRightEyeX: CGFloat {
        if gazeX < 0 {
            // Quando olha para a esquerda, este olho aproxima-se do nariz.
            // Reduzimos ligeiramente esse movimento.
            return gazeX * 0.72
        }

        return gazeX
    }

    @MainActor
    private func animateEyes(enabled: Bool) async {
        gazeX = 0
        gazeY = 0
        blinking = false
        guard enabled else { return }
        // Alterna a direção em cada ciclo.
        var startsLeft = true
        // A primeira piscadela da máscara do canto surge mais cedo.
        var compactBlinkDelay: UInt64 = 1_500_000_000

        while !Task.isCancelled {

            // Olhar em frente.
            try? await Task.sleep(nanoseconds: compact ? compactBlinkDelay : 900_000_000)
            if Task.isCancelled { break }
            compactBlinkDelay = 4_800_000_000

            // Blink normal no centro.
            await blink()
            if Task.isCancelled { break }

            // Continua imóvel durante algum tempo.
            try? await Task.sleep(nanoseconds: compact ? 1_000_000_000 : 1_250_000_000)
            if Task.isCancelled { break }

            // Primeiro lado deste ciclo.
            let firstX: CGFloat = startsLeft ? -4 : 4
            let firstY: CGFloat = startsLeft ? -0.5 : 0.4

            withAnimation(.easeInOut(duration: 0.28)) {
                gazeX = firstX
                gazeY = firstY
            }

            try? await Task.sleep(nanoseconds: 620_000_000)
            if Task.isCancelled { break }

            // Cruza diretamente para o lado oposto.
            let secondX: CGFloat = startsLeft ? 4 : -4
            let secondY: CGFloat = startsLeft ? 0.4 : -0.5

            withAnimation(.easeInOut(duration: 0.34)) {
                gazeX = secondX
                gazeY = secondY
            }

            try? await Task.sleep(nanoseconds: 700_000_000)
            if Task.isCancelled { break }

            // Blink enquanto olha para o segundo lado.
            await blink()
            if Task.isCancelled { break }

            try? await Task.sleep(nanoseconds: 300_000_000)
            if Task.isCancelled { break }

            // Volta suavemente ao centro.
            withAnimation(.easeInOut(duration: 0.28)) {
                gazeX = 0
                gazeY = 0
            }

            // Pausa ao centro antes de piscar.
            try? await Task.sleep(nanoseconds: compact ? 8_000_000_000 : 1_450_000_000)
            if Task.isCancelled { break }

            // Novo blink no centro.
            await blink()
            if Task.isCancelled { break }

            try? await Task.sleep(nanoseconds: compact ? 880_000_000 : 1_100_000_000)
            if Task.isCancelled { break }

            // Próximo ciclo começa pelo lado oposto.
            startsLeft.toggle()
        }
    }

    @MainActor
    private func blink() async {
        withAnimation(.easeIn(duration: 0.07)) {
            blinking = true
        }

        try? await Task.sleep(nanoseconds: 105_000_000)

        if Task.isCancelled { return }

        withAnimation(.easeOut(duration: 0.09)) {
            blinking = false
        }

        try? await Task.sleep(nanoseconds: 90_000_000)
    }
}
