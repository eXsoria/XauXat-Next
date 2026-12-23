// Presentation follows ChatItemView and CIEventView in XauXat 0.0.1 (370).
// Copyright © 2022 SimpleX Chat. See ios/NOTICE.md.
import SwiftUI

struct XauContactNameChange: View {
    let change: ContactNameChange
    @Environment(\.sizeCategory) private var sizeCategory

    private var notice: Text {
        let text = Text(verbatim: "contacto \(change.fromName) alterado para \(change.toName)")
        guard let date = change.createdAt else { return text }
        return text + Text(verbatim: " ") + Text(date, style: .time)
    }

    var body: some View {
        notice
            .font(.caption.weight(.light))
            .foregroundColor(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .textSelection(.disabled)
            .lineLimit(sizeCategory.isAccessibilityCategory ? nil : 4)
            .privacySensitive()
            .accessibilityIdentifier("message.nameChange")
    }
}
