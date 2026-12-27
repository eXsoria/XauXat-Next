import XCTest
@testable import XauXatNext

final class XauDateSeparatorsTests: XCTestCase {
    private var calendar: Calendar = {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "Europe/Lisbon")!
        return value
    }()

    private func day(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private func message(_ byte: UInt8, at date: Date?) -> XauHistory.Message {
        var row = XauHistory.Message(id: Data(repeating: byte, count: 16), text: "A", state: .received)
        row.createdAt = date
        return row
    }

    func testTheFirstEntryAndEveryNewDayGetALine() {
        let rows = [message(1, at: day(2026, 12, 24, 9)), message(2, at: day(2026, 12, 24, 23)),
                    message(3, at: day(2026, 12, 25, 0)), message(4, at: day(2026, 12, 25, 18)),
                    message(5, at: day(2026, 12, 26))]
        let entries = Array(ConversationEntry.ordered(rows, changes: []))
        let lines = XauDateSeparators.starting(entries, calendar: calendar)
        XCTAssertEqual(entries.map { lines[$0.id] != nil }, [true, false, true, false, true])
        XCTAssertEqual(lines[entries[2].id], rows[2].createdAt)
    }

    func testAnEntryWithoutATimeStaysInTheDayBeforeIt() {
        let rows = [message(1, at: nil), message(2, at: day(2026, 12, 24)), message(3, at: nil),
                    message(4, at: day(2026, 12, 24, 13))]
        let entries = Array(ConversationEntry.ordered(rows, changes: []))
        let lines = XauDateSeparators.starting(entries, calendar: calendar)
        XCTAssertEqual(entries.map { lines[$0.id] != nil }, [false, true, false, false])
    }

    func testTheLabelNamesTheYearOnlyWhenItIsNotThisOne() {
        let locale = Locale(identifier: "pt_PT")
        let now = day(2026, 12, 26)
        let recent = XauDateSeparators.label(day(2026, 12, 24), now: now, calendar: calendar, locale: locale)
        XCTAssertTrue(recent.hasPrefix("quinta, ") || recent.hasPrefix("qui., ") || recent.hasPrefix("qui, "), recent)
        XCTAssertTrue(recent.contains("24"), recent)
        XCTAssertFalse(recent.contains("2026"), recent)
        let old = XauDateSeparators.label(day(2025, 3, 2), now: now, calendar: calendar, locale: locale)
        XCTAssertTrue(old.contains("2025"), old)
    }
}
