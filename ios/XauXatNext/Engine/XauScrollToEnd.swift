// FloatingButtons in ChatView.swift and unreadCountText in
// ChatPreviewView.swift, eXsoria/XauXat 67d15d13a. See ios/NOTICE.md.
import Foundation

/// The round button that returns to the end of a conversation shows the
/// messages still to read in place of its arrow.
enum XauScrollToEnd {
    /// - Returns: the count to show, or nil for the arrow.
    static func count(unread: Int) -> String? {
        guard unread > 0 else { return nil }
        return unread > 999 ? "\(unread / 1000)k" : "\(unread)"
    }
}
