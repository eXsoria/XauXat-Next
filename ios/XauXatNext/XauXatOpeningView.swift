// eXsoria/XauXat 8d263036 · Shared/ContentView.swift · AGPL-3.0
// Created by Evgeny Poberezkin on 17/01/2022. Copyright © 2022 SimpleX Chat.
import SwiftUI

struct XauXatOpeningView: View {
    @Environment(\.colorScheme) private var colorScheme
    var showsProgress = true
    private let progressLabel: LocalizedStringKey = "A abrir o XauXat…"

    private let champagne = Color(
        red: 222 / 255,
        green: 206 / 255,
        blue: 175 / 255
    )

    private var openingBackground: Color {
        colorScheme == .dark
            ? Color.black
            : Color(
                red: 244 / 255,
                green: 240 / 255,
                blue: 232 / 255
            )
    }

    private var openingAccent: Color {
        colorScheme == .dark
            ? champagne
            : Color(
                red: 23 / 255,
                green: 19 / 255,
                blue: 14 / 255
            )
    }

    private var openingEye: Color {
        colorScheme == .dark
            ? Color.white
            : Color(
                red: 23 / 255,
                green: 19 / 255,
                blue: 14 / 255
            )
    }

    private var loadingGray: Color {
        colorScheme == .dark
            ? Color(
                red: 145 / 255,
                green: 142 / 255,
                blue: 136 / 255
            )
            : Color(
                red: 105 / 255,
                green: 97 / 255,
                blue: 88 / 255
            )
    }

    var body: some View {
        ZStack {
            openingBackground
                .ignoresSafeArea()

            VStack(spacing: 22) {
                XauXatMask(accent: openingAccent, eyeColor: openingEye)

                Text(verbatim: "xauxat")
                    .font(.custom("Courier", size: 25).weight(.bold))
                    .tracking(2.7)
                    .foregroundStyle(openingAccent)
                    .offset(x: 2)

                progressStatus
            }
        }
    }

    private var progressStatus: some View {
        VStack(spacing: 12) {
            ProgressView()
                .progressViewStyle(.circular)
                .tint(openingAccent)
                .scaleEffect(0.72)
                .frame(width: 20, height: 20)

            Text(progressLabel)
                .font(.system(size: 11.5, weight: .regular))
                .foregroundStyle(loadingGray)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .frame(
                    width: 330,
                    height: 42,
                    alignment: .top
                )
                .lineLimit(2)
                .minimumScaleFactor(0.92)
        }
        .frame(height: 78, alignment: .top)
        .padding(.top, 4)
        .opacity(showsProgress ? 1 : 0)
        .accessibilityHidden(!showsProgress)
    }
}
