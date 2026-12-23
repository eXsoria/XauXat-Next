// Adaptado do XauXat 141caa446 (build 368), apps/ios/Shared.
// 2026-12-21 · UI isolada para iOS. Ver ios/README.md e LICENSE.reference.

import SwiftUI

// XauXatHomeView.swift · controlos e navegação com rótulos em português.
enum XauXatTab: String, CaseIterable, Identifiable {
    case chats
    case groups
    case contacts
    case notes
    case settings

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .chats: "Conversas"
        case .groups: "Grupos"
        case .contacts: "Contactos"
        case .notes: "Cofre"
        case .settings: "Definições"
        }
    }

    var symbol: String {
        switch self {
        case .chats: "bubble.left.and.bubble.right.fill"
        case .groups: "person.3.fill"
        case .contacts: "person.crop.circle.fill"
        case .notes: "lock.square.fill"
        case .settings: "gear"
        }
    }
}

struct XauXatPrimaryButton: View {
    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric(relativeTo: .body) var buttonSize: CGFloat = 16
    let label: LocalizedStringKey
    let enabled: Bool
    var compactLabel = false
    let action: () -> Void

    var body: some View {
        let palette = XauXatPalette(colorScheme)
        Button(action: action) {
            Text(label)
                .font(compactLabel ? .footnote.weight(.semibold) : .system(size: buttonSize, weight: .semibold))
                .tracking(0.2)
                .foregroundStyle(enabled ? palette.ivoryInk : palette.faint)
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(enabled ? palette.ivory : palette.surface)
                .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}

private struct XauXatNavigationSurface: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    let palette: XauXatPalette

    @ViewBuilder func body(content: Content) -> some View {
        if reduceTransparency || contrast == .increased {
            content.background(palette.surface, in: Capsule())
                .overlay(Capsule().stroke(palette.muted, lineWidth: 1).allowsHitTesting(false))
        } else {
            #if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                content.glassEffect(.regular, in: Capsule())
            } else {
                content.background(.regularMaterial, in: Capsule())
            }
            #else
            content.background(.regularMaterial, in: Capsule())
            #endif
        }
    }
}

struct XauXatHeader: View {
    let showsMask: Bool
    let palette: XauXatPalette
    let action: (() -> Void)?
    let qrAction: (() -> Void)?
    var actionLabel: LocalizedStringKey = "Nova conversa"

    var body: some View {
        HStack {
            if showsMask {
                XauXatMask(accent: palette.ivory, eyeColor: palette.ink, compact: true)
            }
            Spacer()

            if qrAction != nil || action != nil {
                HStack(spacing: 0) {
                    if let qrAction {
                        Button(action: qrAction) {
                            Image(systemName: "qrcode.viewfinder")
                                .font(.system(size: 22, weight: .medium))
                                .foregroundStyle(palette.ink)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("Ler código QR")
                    }

                    if let action {
                        Button(action: action) {
                            Image(systemName: "plus")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(palette.ivoryInk)
                                .frame(width: 32, height: 32)
                                .background(palette.ivory, in: Circle())
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel(actionLabel)
                    }
                }
                .buttonStyle(.plain)
                .modifier(XauXatNavigationSurface(palette: palette))
            }
        }
        .frame(height: 48)
        .padding(.horizontal, 22)
        .background(palette.background)
    }
}

struct XauXatBottomNavigation<Content: View>: View {
    let palette: XauXatPalette
    @Binding var selection: XauXatTab
    let unreadCounts: (chats: Int, groups: Int)
    let content: (XauXatTab) -> Content

    private func unreadCount(for tab: XauXatTab) -> Int {
        switch tab {
        case .chats: unreadCounts.chats
        case .groups: unreadCounts.groups
        default: 0
        }
    }

    private func unreadLabel(_ count: Int) -> Text {
        if count <= 0 { return Text(verbatim: "") }
        return count == 1 ? Text("1 mensagem não lida") : Text("\(count) mensagens não lidas")
    }

    @Namespace private var indicator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if #available(iOS 26.0, *) {
            // The system owns the glass lens, interactive drag and scroll edge.
            TabView(selection: $selection) {
                ForEach(XauXatTab.allCases) { tab in
                    Tab(value: tab) {
                        content(tab)
                            .tint(palette.ink)
                    } label: {
                        Label {
                            Text(tab.title)
                        } icon: {
                            tabIcon(tab)
                        }
                    }
                    .badge(unreadCount(for: tab))
                    .accessibilityIdentifier("xauxat.tab.\(tab.rawValue)")
                }
            }
            .tint(palette.selectedTab)
        } else {
            content(selection)
                .safeAreaInset(edge: .bottom, spacing: 0) { floatingBar }
        }
    }

    private func tabIcon(_ tab: XauXatTab) -> Image {
        // Preserve the symbol's color when the native tab bar applies its own tint.
        let color = selection == tab ? palette.selectedTab : palette.unselectedTabIcon
        guard let symbol = UIImage(systemName: tab.symbol) else { return Image(systemName: tab.symbol) }
        return Image(uiImage: symbol.withTintColor(UIColor(color), renderingMode: .alwaysOriginal))
            .renderingMode(.original)
    }

    private var floatingBar: some View {
        HStack(spacing: 0) {
            ForEach(XauXatTab.allCases) { tab in
                let selected = selection == tab
                let count = unreadCount(for: tab)
                Button {
                    selection = tab
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: tab.symbol)
                            .foregroundStyle(selected ? palette.selectedTab : palette.unselectedTabIcon)
                            .font(.system(size: 22))
                            .frame(height: 25)
                            .overlay(alignment: .topTrailing) {
                                if count > 0 {
                                    Text(verbatim: count > 99 ? "99+" : String(count))
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 4)
                                        .frame(minWidth: 18, minHeight: 18)
                                        .background(Color(uiColor: .systemRed), in: Capsule())
                                        .fixedSize()
                                        .offset(x: 12, y: -4)
                                }
                            }
                        Text(tab.title)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .font(.system(size: 10, weight: selected ? .semibold : .medium))
                            .foregroundStyle(selected ? palette.selectedTab : Color.primary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 54)
                    .background {
                        if selected {
                            Capsule()
                                .fill(Color.black.opacity(colorScheme == .dark ? 0.48 : 0.09))
                                .matchedGeometryEffect(id: "selection", in: indicator)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tab.title)
                .accessibilityValue(unreadLabel(count))
                .accessibilityIdentifier("xauxat.tab.\(tab.rawValue)")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .animation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.78), value: selection)
        .padding(4)
        .modifier(XauXatNavigationSurface(palette: palette))
        .overlay(Capsule().stroke(Color.primary.opacity(0.10), lineWidth: 0.5).allowsHitTesting(false))
        .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
        .padding(.horizontal, 18)
        .padding(.vertical, 6)
    }
}
