// Order of menu(_:_:live:) in ChatView.swift, eXsoria/XauXat 67d15d13a.
// See ios/NOTICE.md.

/// What the long-press menu of a message offers, in the order of the
/// original.
enum XauMessageMenu {
    enum Item: Hashable {
        case react, reply, share, copy, edit, forward, information, erase, report
        /// Selecting stands apart, below a separator.
        case separator, select
    }

    static func items(react: Bool, reply: Bool, export: Bool, edit: Bool, forward: Bool,
                      report: Bool, select: Bool) -> [Item] {
        var items: [Item] = []
        if react { items.append(.react) }
        if reply { items.append(.reply) }
        if export { items += [.share, .copy] }
        if edit { items.append(.edit) }
        if forward { items.append(.forward) }
        items += [.information, .erase]
        if report { items.append(.report) }
        // Only a message that can be erased can be selected: the original
        // leaves the entry out instead of dimming it.
        if select { items += [.separator, .select] }
        return items
    }
}
