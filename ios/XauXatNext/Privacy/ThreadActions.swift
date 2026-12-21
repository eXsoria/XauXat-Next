// XauXat 141caa446 · XauXatHomeView.swift, linhas 2031–2100 e 2312–2433.
// 21-12-2026. Ações locais e arbitragem do gesto da lista. Ver LICENSE.reference.
import SwiftUI
import UIKit

private struct XauXatListPan: ViewModifier {
    let horizontal: Bool
    let changed: (CGFloat) -> Void
    let ended: (CGFloat) -> Void

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.gesture(DirectionalPan(horizontal: horizontal, changed: changed, ended: ended))
        } else {
            content.simultaneousGesture(
                DragGesture(minimumDistance: horizontal ? 24 : 8)
                    .onChanged { value in
                        let delta = value.translation
                        guard horizontal == (abs(delta.width) > abs(delta.height) * 1.15) else { return }
                        changed(horizontal ? delta.width : delta.height)
                    }
                    .onEnded { value in ended(horizontal ? value.predictedEndTranslation.width : 0) }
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

enum ThreadAction { case more, archive, lock, delete, mute, favorite, select, open, remove }

struct SwipeThread: View {
    let thread: DemoThread
    let palette: XauXatPalette
    let contacts: Bool
    @Binding var revealed: String?
    let perform: (ThreadAction) -> Void
    @State private var offset: CGFloat = 0
    @State private var dragging = false
    @State private var suppressUntil = Date.distantPast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var width: CGFloat { 272 }
    private var open: Bool { revealed == thread.id }
    private var position: CGFloat { dragging ? offset : open ? -width : 0 }

    var body: some View {
        Button {
            guard !dragging, Date() > suppressUntil else { return }
            if revealed != nil { revealed = nil } else { perform(.open) }
        } label: {
            XauXatChatRow(thread: thread, palette: palette, contactStyle: contacts)
                .background(palette.background)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("thread.\(thread.id)")
        .accessibilityAction(named: Text("Mais")) { perform(.more) }
        .offset(x: position)
        .overlay(alignment: .trailing) {
            HStack(spacing: 0) {
                action("Mais", "ellipsis", palette.ink, palette.raised, .more, "more")
                action("Arquivar", "archivebox.fill", palette.ink, palette.surface, .archive, "archive")
                action(thread.isLocked ? "Destrancar" : "Trancar", thread.isLocked ? "lock.open.fill" : "lock.fill",
                       palette.ivoryInk, palette.ivory, .lock, "lock")
                action(thread.isGroup ? "Limpar" : "Apagar", "trash.fill", .white, .red, contacts ? .remove : .delete, "destructive")
            }
            .frame(width: width)
            .offset(x: position + width)
            .accessibilityHidden(!open)
            .allowsHitTesting(open && !dragging)
        }
        .clipped()
        .contentShape(Rectangle())
        .contextMenu {
            Button("Selecionar") { perform(.select) }
            Button("Mais") { perform(.more) }
            Button("Arquivar") { perform(.archive) }
            Button(thread.isLocked ? LocalizedStringKey("Destrancar") : "Trancar") { perform(.lock) }
        }
        .modifier(XauXatListPan(horizontal: true, changed: track, ended: finish))
        .onDisappear { dragging = false }
    }

    private func action(_ title: LocalizedStringKey, _ symbol: String, _ ink: Color, _ background: Color,
                        _ command: ThreadAction, _ tag: String) -> some View {
        Button { revealed = nil; perform(command) } label: {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 17, weight: .semibold))
                Text(title).font(.system(size: 11, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.75)
            }
            .foregroundStyle(ink)
            .frame(width: width / 4)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).background(background)
        .accessibilityLabel(title)
        .accessibilityIdentifier("xauxat.chatAction.\(tag).\(thread.id)")
    }

    private func track(_ distance: CGFloat) {
        if !open { revealed = nil }
        dragging = true
        offset = min(0, max(-width, (open ? -width : 0) + distance))
    }

    private func finish(_ projected: CGFloat) {
        guard dragging else { return }
        let expand = open ? projected - width < -width * 0.65 : offset < -width * 0.30 || projected < -width * 0.45
        suppressUntil = Date().addingTimeInterval(0.20)
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
            revealed = expand ? thread.id : nil
            dragging = false
        }
    }
}

struct ThreadOptions: View {
    let thread: DemoThread
    let palette: XauXatPalette
    let choose: (ThreadAction) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                HStack(spacing: 13) {
                    XauXatAvatar(name: thread.name, size: 48)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(thread.name).font(.system(size: 17, weight: .semibold))
                        Text("Opções da conversa").font(.system(size: 13)).foregroundStyle(palette.muted)
                    }
                    Spacer()
                }.padding(.vertical, 16)
                option(thread.isMuted ? "Reativar som" : "Silenciar", "bell", .mute)
                option(thread.isFavorite ? "Remover dos favoritos" : "Favorito", "star", .favorite)
                option("Arquivar", "archivebox", .archive)
                    .accessibilityIdentifier("xauxat.more.archive.\(thread.id)")
                option(thread.isLocked ? "Destrancar" : "Trancar", "lock", .lock)
                option("Selecionar", "checkmark.circle", .select)
                option(thread.isGroup ? "Limpar conversa" : "Apagar conversa", "bubble.left", .delete)
                if !thread.isGroup { option("Apagar contacto", "person.crop.circle.badge.xmark", .remove) }
                Button("Cancelar") { dismiss() }.padding()
            }
            .padding(.horizontal, 22)
        }
        .buttonStyle(.plain)
        .foregroundStyle(palette.ink)
        .background(palette.background.ignoresSafeArea())
    }

    private func option(_ title: LocalizedStringKey, _ icon: String, _ command: ThreadAction) -> some View {
        VStack(spacing: 0) {
            Divider()
            Button { choose(command) } label: {
                Label(title, systemImage: icon)
                    .frame(maxWidth: .infinity, minHeight: 55, alignment: .leading)
                    .foregroundStyle(command == .delete || command == .remove ? palette.danger : palette.ink)
                    .contentShape(Rectangle())
            }
        }
    }
}
