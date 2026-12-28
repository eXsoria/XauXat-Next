import SwiftUI
@main struct AppFixture: App {
    var body: some Scene { WindowGroup { SyntheticChatGestures() } }
}
private struct SyntheticChatGestures: View {
    @State private var searching = false
    @State private var reply = "neutral"
    @State private var value = 0.5
    @State private var opened = false
    var body: some View {
        VStack {
            Text(verbatim: reply)
            if searching { Text("searchShown") }
            if opened { Text("opened") }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(0..<40) { index in
                        if ProcessInfo.processInfo.arguments.contains("plain") {
                        TestRowWithoutMenu<AnyView>(palette: XauXatPalette(.light), locked: false, archived: false, action: { action in
                            if case .open = action { opened = true }
                        }, content: {
                            AnyView(Text(verbatim: "room-\(index)").frame(maxWidth: .infinity, minHeight: 65).contentShape(Rectangle()))
                        })
                        } else {
                        XauGroupRowActions<AnyView>(palette: XauXatPalette(.light), locked: false, archived: false, action: { action in
                            if case .open = action { opened = true }
                        }, content: {
                            AnyView(Text(verbatim: "room-\(index)").frame(maxWidth: .infinity, minHeight: 65).contentShape(Rectangle()))
                        })
                        }
                    }
                }
            }
            .modifier(XauSearchPull(searching: $searching, query: ""))
            ScrollView {
                VStack(spacing: 16) {
                    XauReplyGesture(outgoing: false, reply: { reply = "replyIn" }) {
                        Text("incoming").frame(width: 188, height: 48).background(Color.gray.opacity(0.1))
                    } reactions: {
                        Text("reaction").frame(width: 166, height: 40)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    XauReplyGesture(outgoing: true, reply: { reply = "replyOut" }) {
                        VStack {
                            Text("outgoing").frame(width: 188, height: 46)
                            Slider(value: $value).accessibilityIdentifier("seek")
                                .background(GeometryReader { proxy in
                                    Color.clear.preference(key: XauSeekBarBounds.self,
                                                           value: proxy.frame(in: .global).insetBy(dx: -4, dy: -6))
                                })
                        }
                        .frame(width: 220)
                        .background(Color.green.opacity(0.15))
                    } reactions: { EmptyView() }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .padding()
            }
            .background(Color.gray.opacity(0.1))
        }
        .environment(\.colorScheme, .light)
    }
}
