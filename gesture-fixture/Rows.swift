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

private struct XauRowRevealedKey: EnvironmentKey {
    static let defaultValue = false
}

private struct XauSwipingRowKey: EnvironmentKey {
    static let defaultValue: Binding<UUID?> = .constant(nil)
}

extension EnvironmentValues {
    var xauRowRevealed: Bool {
        get { self[XauRowRevealedKey.self] }
        set { self[XauRowRevealedKey.self] = newValue }
    }
    var xauSwipingRow: Binding<UUID?> {
        get { self[XauSwipingRowKey.self] }
        set { self[XauSwipingRowKey.self] = newValue }
    }
}

/// Search observes the list without taking over a row's horizontal gesture.
struct XauSearchPull: ViewModifier {
    @Binding var searching: Bool
    let query: String
    var enabled = true
    @State private var activeRow: UUID?

    nonisolated static func changesSearch(distance: CGFloat, visible: Bool, swiping: Bool, query: String) -> Bool {
        guard !swiping, query.isEmpty else { return false }
        return visible ? distance <= -28 : distance >= 38
    }

    func body(content: Content) -> some View {
        content
            .environment(\.xauSwipingRow, $activeRow)
            .modifier(XauXatListPan(horizontal: false) { distance in
                if enabled && Self.changesSearch(distance: distance, visible: searching,
                                                 swiping: activeRow != nil, query: query) {
                    withAnimation(.easeOut(duration: 0.20)) { searching = distance > 0 }
                }
            } ended: { _ in })
    }
}

// Reject the other axis before recognition. Filtering in DragGesture.onChanged
// alone can leave a row holding a vertical pan that belongs to the scroll view.
struct XauXatListPan: ViewModifier {
    let horizontal: Bool
    let changed: (CGFloat) -> Void
    let ended: (CGFloat) -> Void
    @Environment(\.xauSwipingRow) private var activeRow
    @State private var token = UUID()

    private func move(_ distance: CGFloat) {
        if horizontal && activeRow.wrappedValue != token { activeRow.wrappedValue = token }
        changed(distance)
    }

    private func finish(_ projected: CGFloat) {
        ended(projected)
        if horizontal && activeRow.wrappedValue == token { activeRow.wrappedValue = nil }
    }

    func body(content: Content) -> some View {
        observed(content).onDisappear {
            if horizontal && activeRow.wrappedValue == token { activeRow.wrappedValue = nil }
        }
    }

    @ViewBuilder private func observed(_ content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.gesture(DirectionalPan(horizontal: horizontal, changed: move, ended: finish))
        } else {
            content.simultaneousGesture(
                DragGesture(minimumDistance: horizontal ? 24 : 8)
                    .onChanged { value in
                        let delta = value.translation
                        guard horizontal == (abs(delta.width) > abs(delta.height) * 1.15) else { return }
                        move(horizontal ? delta.width : delta.height)
                    }
                    .onEnded { value in finish(horizontal ? value.predictedEndTranslation.width : 0) }
            )
        }
    }

    @available(iOS 18.0, *)
    private struct DirectionalPan: UIGestureRecognizerRepresentable {
        let horizontal: Bool
        let changed: (CGFloat) -> Void
        let ended: (CGFloat) -> Void

        func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
            Coordinator(horizontal: horizontal)
        }

        func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
            let pan = UIPanGestureRecognizer()
            pan.maximumNumberOfTouches = 1
            pan.delegate = context.coordinator
            return pan
        }

        func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
            let delta = pan.translation(in: nil)
            switch pan.state {
            case .began, .changed:
                changed(horizontal ? delta.x : delta.y)
            case .ended:
                ended(horizontal ? delta.x + pan.velocity(in: nil).x * 0.2 : 0)
            case .cancelled, .failed:
                ended(0)
            default: break
            }
        }

        final class Coordinator: NSObject, UIGestureRecognizerDelegate {
            let horizontal: Bool
            init(horizontal: Bool) { self.horizontal = horizontal }

            func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
                guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
                let delta = pan.translation(in: nil)
                let direction = delta == .zero ? pan.velocity(in: nil) : delta
                return horizontal == (abs(direction.x) > abs(direction.y) * 1.15)
            }

            func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                                   shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
                // Search observes vertical movement without consuming scrolling or refresh.
                !horizontal && other is UIPanGestureRecognizer
            }
        }
    }
}

struct XauGroupRowActions<Content: View>: View {
    enum Action { case open, lock, archive }
    let palette: XauXatPalette
    let locked: Bool
    let archived: Bool
    let action: (Action) -> Void
    @ViewBuilder let content: () -> Content
    @State private var offset: CGFloat = 0
    @State private var start: CGFloat?
    @State private var ignoreTap = false
    private var width: CGFloat { archived ? 78 : 156 }
    private var lockTitle: String { locked ? "Destrancar" : "Trancar" }
    private var archiveTitle: String { archived ? "Mostrar" : "Arquivar" }

    var body: some View {
        Button {
            guard !ignoreTap, start == nil else { return }
            if offset < 0 { close() } else { action(.open) }
        } label: { content() }
        .buttonStyle(.plain)
        .environment(\.xauRowRevealed, offset < -1)
        .background(palette.background)
        .offset(x: offset)
        .contentShape(Rectangle())
        .modifier(XauXatListPan(horizontal: true, changed: move, ended: end))
        .contextMenu {
            Button { perform(.archive) } label: { Label(archiveTitle, systemImage: "archivebox") }
            if !archived {
                Button { perform(.lock) } label: { Label(lockTitle, systemImage: locked ? "lock.open" : "lock") }
            }
        }
        .accessibilityAction(named: Text(archiveTitle)) { perform(.archive) }
        .overlay(alignment: .trailing) {
            if offset < -1 {
                HStack(spacing: 0) {
                    item(archiveTitle, symbol: "archivebox.fill", option: .archive)
                        .foregroundStyle(palette.ink).background(palette.surface)
                    if !archived {
                        item(lockTitle, symbol: locked ? "lock.open.fill" : "lock.fill", option: .lock)
                            .foregroundStyle(palette.ivoryInk).background(palette.ivory)
                    }
                }
                .frame(width: width)
                .frame(width: -offset, alignment: .leading).clipped()
                .allowsHitTesting(offset <= -width * 0.85)
            }
        }
        .clipped()
        .onDisappear(perform: close)
    }

    private func item(_ title: String, symbol: String, option: Action) -> some View {
        Button { perform(option) } label: {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 17, weight: .semibold))
                Text(verbatim: title).font(.system(size: 11, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.75)
            }
            .frame(width: 78).frame(maxHeight: .infinity).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func perform(_ option: Action) {
        close()
        action(option)
    }

    private func move(_ distance: CGFloat) {
        if start == nil { start = offset }
        offset = min(0, max(-width, (start ?? 0) + distance))
    }

    private func end(_ projected: CGFloat) {
        guard let start else { return }
        let show = start < 0 ? start + projected < -width * 0.65 :
            offset < -width * 0.30 || projected < -width * 0.45
        self.start = nil
        ignoreTap = true
        withAnimation(.easeOut(duration: 0.18)) { offset = show ? -width : 0 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { ignoreTap = false }
    }

    private func close() {
        start = nil
        withAnimation(.easeOut(duration: 0.18)) { offset = 0 }
    }
}

struct TestRowWithoutMenu<Content: View>: View {
    enum Action { case open, lock, archive }
    let palette: XauXatPalette
    let locked: Bool
    let archived: Bool
    let action: (Action) -> Void
    @ViewBuilder let content: () -> Content
    @State private var offset: CGFloat = 0
    @State private var start: CGFloat?
    @State private var ignoreTap = false
    private var width: CGFloat { archived ? 78 : 156 }
    private var lockTitle: String { locked ? "Destrancar" : "Trancar" }
    private var archiveTitle: String { archived ? "Mostrar" : "Arquivar" }

    var body: some View {
        Button {
            guard !ignoreTap, start == nil else { return }
            if offset < 0 { close() } else { action(.open) }
        } label: { content() }
        .buttonStyle(.plain)
        .environment(\.xauRowRevealed, offset < -1)
        .background(palette.background)
        .offset(x: offset)
        .contentShape(Rectangle())
        .modifier(XauXatListPan(horizontal: true, changed: move, ended: end))
        .accessibilityAction(named: Text(archiveTitle)) { perform(.archive) }
        .overlay(alignment: .trailing) {
            if offset < -1 {
                HStack(spacing: 0) {
                    item(archiveTitle, symbol: "archivebox.fill", option: .archive)
                        .foregroundStyle(palette.ink).background(palette.surface)
                    if !archived {
                        item(lockTitle, symbol: locked ? "lock.open.fill" : "lock.fill", option: .lock)
                            .foregroundStyle(palette.ivoryInk).background(palette.ivory)
                    }
                }
                .frame(width: width)
                .frame(width: -offset, alignment: .leading).clipped()
                .allowsHitTesting(offset <= -width * 0.85)
            }
        }
        .clipped()
        .onDisappear(perform: close)
    }

    private func item(_ title: String, symbol: String, option: Action) -> some View {
        Button { perform(option) } label: {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 17, weight: .semibold))
                Text(verbatim: title).font(.system(size: 11, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.75)
            }
            .frame(width: 78).frame(maxHeight: .infinity).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func perform(_ option: Action) {
        close()
        action(option)
    }

    private func move(_ distance: CGFloat) {
        if start == nil { start = offset }
        offset = min(0, max(-width, (start ?? 0) + distance))
    }

    private func end(_ projected: CGFloat) {
        guard let start else { return }
        let show = start < 0 ? start + projected < -width * 0.65 :
            offset < -width * 0.30 || projected < -width * 0.45
        self.start = nil
        ignoreTap = true
        withAnimation(.easeOut(duration: 0.18)) { offset = show ? -width : 0 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { ignoreTap = false }
    }

    private func close() {
        start = nil
        withAnimation(.easeOut(duration: 0.18)) { offset = 0 }
    }
}
enum ReplySwipe {
    static func offset(_ drag: CGSize, outgoing: Bool) -> CGFloat {
        let sign: CGFloat = outgoing ? -1 : 1
        let distance = drag.width * sign
        guard distance > abs(drag.height) * 1.3 else { return 0 }
        return min(distance * 0.72, 56) * sign
    }

    static func activates(_ drag: CGSize, outgoing: Bool) -> Bool {
        abs(offset(drag, outgoing: outgoing)) >= 42
    }
}
struct XauSeekBarBounds: PreferenceKey {
    static var defaultValue: CGRect? { nil }
    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) {
        if let frame = nextValue() { value = frame }
    }
}

struct XauReplyGesture<Content: View, Reactions: View>: View {
    let outgoing: Bool
    let reply: (() -> Void)?
    @ViewBuilder let content: () -> Content
    @ViewBuilder let reactions: () -> Reactions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState(resetTransaction: Transaction(animation: .spring(response: 0.25)))
    private var drag: CGSize = .zero
    @State private var seekBar: CGRect?

    var body: some View {
        let distance = reply == nil ? 0 : ReplySwipe.offset(drag, outgoing: outgoing)
        VStack(alignment: outgoing ? .trailing : .leading, spacing: 3) {
            content()
                .contentShape(Rectangle())
                .background(alignment: outgoing ? .trailing : .leading) {
                    Image(systemName: "arrowshape.turn.up.left")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .opacity(min(1, Double(abs(distance)) / 40))
                        .offset(x: outgoing ? 28 : -28)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .onPreferenceChange(XauSeekBarBounds.self) { seekBar = $0 }
                .simultaneousGesture(
                    DragGesture(minimumDistance: 12, coordinateSpace: .global)
                        .updating($drag) { value, drag, _ in
                            guard reply != nil, seekBar?.contains(value.startLocation) != true else { return }
                            drag = value.translation
                        }
                        .onEnded { value in
                            guard let reply, seekBar?.contains(value.startLocation) != true,
                                  ReplySwipe.activates(value.translation, outgoing: outgoing) else { return }
                            withAnimation(reduceMotion ? nil : .default) { reply() }
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        },
                    including: reply == nil ? .subviews : .all
                )
                .accessibilityActions {
                    if let reply { Button("Responder", action: reply) }
                }
            reactions()
        }
        .offset(x: distance)
    }
}
