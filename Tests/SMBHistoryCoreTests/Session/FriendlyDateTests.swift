import Foundation
import Testing
@testable import SMBHistoryCore

private let enUS = Locale(identifier: "en_US")

/// Friday 4 December 2026, noon UTC.
private let now = date(2026, 12, 4, 12, 0)

private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date {
    utcCalendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
}

/// ICU puts a narrow no-break space before AM/PM.
private func plain(_ text: String) -> String { text.replacingOccurrences(of: "\u{202F}", with: " ") }

private func day(_ date: Date, locale: Locale = enUS) -> String {
    FriendlyDate.day(date, now: now, calendar: utcCalendar, locale: locale)
}

@Test func todayAndYesterdayAreNamed() {
    #expect(day(date(2026, 12, 4, 8, 0)) == "Today")
    #expect(day(date(2026, 12, 3, 17, 45)) == "Yesterday")
}

@Test func otherDaysAreWeekdayMonthAndDay() {
    #expect(day(date(2026, 11, 30, 9, 12)) == "Monday, Nov 30")
    #expect(day(date(2026, 11, 28, 23, 59)) == "Saturday, Nov 28")
    #expect(day(date(2026, 11, 14, 9, 12)) == "Saturday, Nov 14")
}

@Test func theOrderFollowsTheLocale() {
    let text = day(date(2026, 11, 14, 9, 12), locale: Locale(identifier: "en_GB"))
    #expect(text.hasPrefix("Saturday"))
    #expect(text.contains("14 Nov"))  // day before month, as the locale has it
}

@Test func aDateFromAnotherYearAddsTheYear() {
    #expect(day(date(2025, 11, 14, 9, 12)) == "Friday, Nov 14, 2025")
}

@Test func theTimeIsTheTimeOfDay() {
    #expect(plain(FriendlyDate.time(date(2026, 12, 3, 2, 0), calendar: utcCalendar, locale: enUS)) == "2:00 AM")
    #expect(plain(FriendlyDate.time(date(2026, 11, 14, 21, 5), calendar: utcCalendar, locale: enUS)) == "9:05 PM")
}

@Test func theFullDateIsTheDayAndTheTime() {
    func full(_ date: Date) -> String { plain(FriendlyDate.full(date, now: now, calendar: utcCalendar, locale: enUS)) }
    #expect(full(date(2026, 12, 3, 23, 0)) == "Yesterday, 11:00 PM")
    #expect(full(date(2026, 11, 14, 9, 12)) == "Saturday, Nov 14, 9:12 AM")
}

@Test func rowsOnOneDayShareASectionAndSectionsRunNewestFirst() {
    let evening = Row(moment: .capture(Capture(token: "a", date: date(2026, 12, 3, 23, 0))))
    let morning = Row(moment: .capture(Capture(token: "b", date: date(2026, 12, 3, 9, 0))))
    let older = Row(moment: .capture(Capture(token: "c", date: date(2026, 11, 14, 9, 12))))
    let sections = DaySection.group([Row(moment: .now), evening, morning, older], calendar: utcCalendar)
    #expect(sections.map(\.rows) == [[evening, morning], [older]])
    #expect(sections.map { $0.title(now: now, calendar: utcCalendar, locale: enUS) } == ["Yesterday", "Saturday, Nov 14"])
}

@Test func aRowReadsItsFullDateOutOfContext() {
    let row = Row(moment: .capture(Capture(token: "a", date: date(2026, 12, 3, 23, 0))))
    #expect(plain(row.full(now: now, calendar: utcCalendar, locale: enUS)) == "Yesterday, 11:00 PM")
    #expect(plain(row.time(calendar: utcCalendar, locale: enUS)) == "11:00 PM")
    #expect(Row(moment: .now).full(now: now, calendar: utcCalendar, locale: enUS) == "Now")
}
