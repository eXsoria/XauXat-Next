// Adaptado de eXsoria/XauXat, 141caa446 (build 368), apps/ios/Shared/Views/XauXatSettingsStyle.swift.
// Paleta e componentes de definições. A conversão ARGB e a cor de fundo são agora locais.
// 2026-12-21 · UI isolada para iOS. Ver ios/README.md e LICENSE.reference.

import SwiftUI
import UIKit

private extension Color {
    init(argb: UInt32) {
        func channel(_ shift: Int) -> Double { Double((argb >> shift) & 255) / 255 }
        self.init(.sRGB, red: channel(16), green: channel(8), blue: channel(0), opacity: channel(24))
    }
}

struct XauXatPalette {
    let selectedTab = Color(argb: 0xFF917140)
    let unselectedTabIcon = Color(argb: 0xFFDDD4C5)
    let background: Color
    let surface: Color
    let raised: Color
    let ink: Color
    let muted: Color
    let faint: Color
    let line: Color
    let ivory: Color
    let ivoryInk: Color
    let danger: Color
    let success: Color

    init(_ scheme: ColorScheme) {
        if scheme == .dark {
            background = Color(argb: 0xFF12100C)
            surface = Color(argb: 0xFF1C1812)
            raised = Color(argb: 0xFF252018)
            ink = Color(red: 244 / 255, green: 240 / 255, blue: 232 / 255)
            muted = Color(red: 139 / 255, green: 135 / 255, blue: 127 / 255)
            faint = Color(red: 74 / 255, green: 72 / 255, blue: 67 / 255)
            line = Color(red: 37 / 255, green: 35 / 255, blue: 31 / 255)
            ivory = Color(red: 222 / 255, green: 206 / 255, blue: 175 / 255)
            ivoryInk = Color(red: 23 / 255, green: 19 / 255, blue: 14 / 255)
            danger = Color(red: 239 / 255, green: 89 / 255, blue: 89 / 255)
            success = Color(red: 116 / 255, green: 179 / 255, blue: 122 / 255)
        } else {
            background = Color(red: 244 / 255, green: 240 / 255, blue: 232 / 255)
            surface = Color(red: 234 / 255, green: 227 / 255, blue: 215 / 255)
            raised = Color(red: 221 / 255, green: 212 / 255, blue: 198 / 255)
            ink = Color(red: 23 / 255, green: 19 / 255, blue: 14 / 255)
            muted = Color(red: 105 / 255, green: 97 / 255, blue: 88 / 255)
            faint = Color(red: 148 / 255, green: 139 / 255, blue: 128 / 255)
            line = Color(red: 207 / 255, green: 196 / 255, blue: 180 / 255)
            ivory = Color(red: 23 / 255, green: 19 / 255, blue: 14 / 255)
            ivoryInk = Color(red: 244 / 255, green: 240 / 255, blue: 232 / 255)
            danger = Color(red: 184 / 255, green: 41 / 255, blue: 41 / 255)
            success = Color(red: 62 / 255, green: 120 / 255, blue: 71 / 255)
        }
    }
}

struct XauXatSectionTitle: View {
    let title: LocalizedStringKey
    let palette: XauXatPalette

    init(_ title: LocalizedStringKey, palette: XauXatPalette) {
        self.title = title
        self.palette = palette
    }

    var body: some View {
        Text(title)
            .font(.caption2.weight(.bold))
            .foregroundStyle(palette.muted)
            .padding(.leading, 5)
            .padding(.bottom, 8)
            .accessibilityAddTraits(.isHeader)
    }
}

struct XauXatSettingsCard<Content: View>: View {
    let palette: XauXatPalette
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content() }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.surface)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

// iOS 15 also supports Dynamic Type. Give values and examples the full
// width underneath their labels before two columns become hard to read.
struct XauSettingsPair<Label: View, Value: View>: View {
    @Environment(\.dynamicTypeSize) private var size
    @ViewBuilder let label: () -> Label
    @ViewBuilder let value: () -> Value

    var body: some View {
        Group {
            if size >= .xxxLarge {
                VStack(alignment: .leading, spacing: 5) { label(); value() }
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(spacing: 10) { label(); Spacer(minLength: 0); value() }
            }
        }
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}

// XauXatSettingsStyle.swift · 8d263036
struct XauXatSettingsRow: View {
    let palette: XauXatPalette
    let symbol: String
    let title: LocalizedStringKey
    var value: String? = nil
    var showSeparator: Bool = true
    var selected = false
    var showsChevron = true
    @ScaledMetric(relativeTo: .subheadline) var labelSize: CGFloat = 14
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .regular))
                .foregroundStyle(palette.muted)
                .frame(width: 24)
                .accessibilityHidden(true)
            Text(title)
                .font(.system(size: labelSize, weight: .regular, design: .default))
                .foregroundStyle(palette.ink)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 10)
            Spacer(minLength: 0)
            if let value {
                Text(value)
                    .font(.caption2)
                    .foregroundStyle(palette.muted)
            }
            if selected || showsChevron {
                Image(systemName: selected ? "checkmark" : "chevron.forward")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(selected ? palette.ink : palette.faint)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 59)
        .overlay(alignment: .bottom) {
            if showSeparator {
                Rectangle()
                    .fill(palette.line)
                    .frame(height: 1)
                    .padding(.leading, 54)
            }
        }
        .contentShape(Rectangle())
        .opacity(isEnabled || selected ? 1 : 0.5)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct XauXatSettingsPage<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    var spacing: CGFloat = 26
    @ViewBuilder let content: () -> Content

    var body: some View {
        let palette = XauXatPalette(scheme)
        ScrollView {
            VStack(alignment: .leading, spacing: spacing, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(22)
        }
        .background(palette.background.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .tint(palette.ivory)
    }
}

struct XauXatSettingsFooter<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8, content: content)
            .font(.caption2)
            .foregroundStyle(XauXatPalette(scheme).muted)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 5)
            .padding(.top, 18)
    }
}

// Use this for controls that need their own layout, such as pickers and toggles.
struct XauXatSettingsSection<Content: View, Header: View, Footer: View>: View {
    @Environment(\.colorScheme) private var scheme
    @ScaledMetric(relativeTo: .subheadline) private var labelSize: CGFloat = 14
    let content: Content
    let header: Header
    let footer: Footer

    init(@ViewBuilder content: () -> Content,
         @ViewBuilder header: () -> Header = { EmptyView() },
         @ViewBuilder footer: () -> Footer = { EmptyView() }) {
        self.content = content()
        self.header = header()
        self.footer = footer()
    }

    var body: some View {
        let palette = XauXatPalette(scheme)
        VStack(alignment: .leading, spacing: 0) {
            if Header.self != EmptyView.self {
                header
                    .font(.caption2.weight(.bold))
                    .textCase(.uppercase)
                    .foregroundStyle(palette.muted)
                    .padding(.leading, 5)
                    .padding(.bottom, 8)
                    .accessibilityAddTraits(.isHeader)
            }
            XauXatSettingsCard(palette: palette) {
                VStack(alignment: .leading, spacing: 0) { content }
                    .font(.system(size: labelSize))
                    .padding(.horizontal, 16)
            }
            if Footer.self != EmptyView.self {
                XauXatSettingsFooter { footer }
            }
        }
    }
}

extension View {
    func xauXatSettingsField() -> some View {
        padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 59, alignment: .leading)
    }
}

struct XauXatSettingsActionStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let palette = XauXatPalette(scheme)
        configuration.label
            .foregroundStyle(configuration.role == .destructive ? palette.danger : palette.ink)
            .xauXatSettingsField()
            .contentShape(Rectangle())
            .opacity(enabled && !configuration.isPressed ? 1 : 0.5)
    }
}

struct XauXatSettingsDivider: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Rectangle().fill(XauXatPalette(scheme).line).frame(height: 1)
    }
}

// Modal settings use the same navigation treatment as pushed pages. The
// presenter still owns cancellation and any authentication in progress.
struct XauXatSettingsOptionsPage<Content: View>: View {
    let title: LocalizedStringKey
    let close: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        NavigationView {
            XauXatSettingsPage(spacing: 0, content: content)
                .buttonStyle(.plain)
                .navigationTitle(title)
                .toolbar {
                    ToolbarItem(placement: .navigationBarLeading) {
                        XauXatSettingsBackButton(action: close)
                    }
                }
        }
        .navigationViewStyle(.stack)
    }
}

struct XauXatSettingsBackButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.backward")
                .font(.system(size: 18, weight: .semibold))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Cancelar")
        .accessibilityIdentifier("xauxat.settings.back")
    }
}

// Retain native list editing, swipe actions, search, and lazy row creation.
struct XauXatSettingsList<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    @ScaledMetric(relativeTo: .subheadline) var labelSize: CGFloat = 14
    var isForm = false
    @ViewBuilder let content: () -> Content

    private var palette: XauXatPalette { XauXatPalette(scheme) }

    var body: some View {
        Group {
            if isForm {
                Form { rows }
            } else {
                List { rows }.listStyle(.insetGrouped)
            }
        }
        .font(.system(size: labelSize))
        .environment(\.defaultMinListRowHeight, 59)
        .modifier(XauXatSettingsListBackground())
        .padding(.horizontal, 4)
        .background(palette.background.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .tint(palette.ivory)
    }

    @ViewBuilder private var rowBackground: some View {
        if #available(iOS 16.0, *) {
            palette.surface
        } else {
            palette.surface.background(LegacySettingsBackground())
        }
    }

    private var rows: some View {
        content()
            .listRowBackground(rowBackground)
            .listRowSeparatorTint(palette.line)
    }
}

private struct XauXatSettingsListBackground: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            content.scrollContentBackground(.hidden)
        } else {
            content
        }
    }
}

// On iOS 15 clear only the table containing this row, never all app tables.
private struct LegacySettingsBackground: UIViewRepresentable {
    final class Background: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            var parent = superview
            while let container = parent {
                if let table = container as? UITableView {
                    table.backgroundColor = .clear
                    return
                }
                parent = container.superview
            }
        }
    }

    func makeUIView(context: Context) -> Background { Background() }
    func updateUIView(_ uiView: Background, context: Context) {}
}
