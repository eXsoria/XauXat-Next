// Rules of ChatView.swift (DateSeparator, getItemSeparation),
// eXsoria/XauXat 67d15d13a. See ios/NOTICE.md.
import Foundation

/// A line with the day stands above the first entry shown and above every
/// entry that starts another day.
enum XauDateSeparators {
    /// The entries that start a day, with the date to show above them.
    /// An entry without a time belongs to the day before it.
    static func starting(_ entries: [ConversationEntry], calendar: Calendar = .current) -> [ConversationEntry.ID: Date] {
        var result: [ConversationEntry.ID: Date] = [:]
        var previous: Date?
        for entry in entries {
            guard let date = entry.date else { continue }
            if previous.map({ !calendar.isDate(date, inSameDayAs: $0) }) ?? true { result[entry.id] = date }
            previous = date
        }
        return result
    }

    /// «qui., 24/12» style of the original: short weekday, then day and
    /// short month, with the year only when it is not the current one.
    static func label(_ date: Date, now: Date = Date(), calendar: Calendar = .current,
                      locale: Locale = .current) -> String {
        var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        style = style.locale(locale)
        let weekday = date.formatted(style.weekday(.abbreviated))
        let sameYear = calendar.isDate(date, equalTo: now, toGranularity: .year)
        let day = date.formatted(sameYear ? style.day().month(.abbreviated)
                                          : style.day().month(.abbreviated).year())
        return "\(weekday), \(day)"
    }
}

extension ConversationEntry {
    var date: Date? {
        switch self {
        case let .text(row): return row.createdAt
        case let .rename(change): return change.createdAt
        }
    }
}
