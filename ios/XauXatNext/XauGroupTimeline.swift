// XauXat 8d263036 · Chat/ChatView.swift and FloatingButtons · AGPL-3.0
// Uses the same adapter and hosting cells as direct conversations.
import SwiftUI

struct XauGroupScrollItem: Identifiable, Hashable {
    let id: String
    let gap: CGFloat
}

struct XauGroupTimeline<Row: View>: View {
    typealias Scroll = EndlessScrollView<XauGroupScrollItem>
    let lines: [XauMessageGrouping.GroupLine]
    let covered: Bool
    @Binding var visibleID: String?
    let dismissKeyboard: () -> Void
    let row: (XauMessageGrouping.GroupLine, Scroll) -> Row
    @Environment(\.self) private var environment
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scroll = Scroll(frame: .zero)
    @State private var following = true

    var body: some View {
        let items = lines.reversed().map {
            XauGroupScrollItem(id: $0.id, gap: XauMessageGrouping.gap(closes: $0.closes))
        }
        return GeometryReader { bounds in
            let size = bounds.size
            ZStack(alignment: .bottomTrailing) {
                ScrollRepresentable(scrollView: scroll, items: items, opening: nil,
                                    following: following, covered: covered, query: "",
                                    onLayout: updateViewport, onBeginDragging: dismissKeyboard) { index, item in
                    let line = lines[lines.count - 1 - index]
                    return VStack(spacing: 0) {
                        if let day = line.day { XauDateSeparator(date: day) }
                        row(line, scroll)
                            .environment(\.xauBubbleTail, line.closes && !line.row.hidden &&
                                         line.row.file?.hidesTail(caption: line.row.text) != true)
                            .environment(\.xauBubbleWidth, XauMessageGrouping.groupWidth(in: size.width))
                            .padding(.bottom, item.gap)
                    }
                    .padding(.leading, 12).padding(.trailing, 16)
                    .frame(width: size.width)
                    .environment(\.self, environment)
                    .id(item.id)
                }
                .contentShape(Rectangle())
                .onTapGesture(perform: dismissKeyboard)
                if !following && !items.isEmpty {
                    Button {
                        if reduceMotion { scroll.scrollToBottom() }
                        else { scroll.scrollToBottomAnimated() }
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 16, weight: .semibold))
                            .frame(width: 44, height: 44)
                            .background(.thinMaterial, in: Circle())
                    }
                    .accessibilityLabel("Ir para a última mensagem")
                    .accessibilityIdentifier("group.message.latest")
                    .padding()
                }
            }
        }
        .onDisappear { visibleID = nil }
    }

    private func updateViewport(_ source: Scroll) {
        guard source === scroll else { return }
        var lowest: GroupReadEdge.Edge?
        var atEnd = lines.isEmpty
        for cell in source.listState.visibleItems {
            let bottom = cell.view.frame.maxY - source.contentOffset.y
            if cell.index == 0 { atEnd = bottom <= source.bounds.height + 1 }
            GroupReadEdge.reduce(value: &lowest) {
                GroupReadEdge.value(cell.item.id, bottom: bottom - cell.item.gap, height: source.bounds.height)
            }
        }
        let visible = covered ? nil : lowest?.id
        if visibleID != visible { visibleID = visible }
        if following != atEnd { following = atEnd }
    }
}
