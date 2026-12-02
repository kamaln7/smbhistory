import Foundation
import Testing
@testable import SMBHistoryCore

private let zone = TimeZone(secondsFromGMT: 2 * 3600)!
private let locale = Locale(identifier: "en_US")
private let calendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    calendar.locale = locale
    return calendar
}()

private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int, _ second: Int = 0) -> Date {
    calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))!
}

/// The current time zone is +02:00 here: 2026-12-03 13:00 local.
private let now = date(2026, 12, 3, 13, 0)

private func text(_ date: Date) -> DateText {
    let result = RelativeDates.text(for: date, relativeTo: now, calendar: calendar, locale: locale)
    // Recent systems separate the time from AM/PM with a narrow no-break space.
    return DateText(relative: result.relative, absolute: result.absolute.replacingOccurrences(of: "\u{202F}", with: " "))
}

struct RelativeDatesTests {
    @Test func underAMinuteIsJustNowIncludingTheSlightFuture() {
        #expect(text(now.addingTimeInterval(-59)).relative == "Just now")
        #expect(text(now).relative == "Just now")
        #expect(text(now.addingTimeInterval(30)).relative == "Just now")
    }

    @Test func minutesAndHoursAreNamedAndCapitalised() {
        #expect(text(now.addingTimeInterval(-5 * 60)).relative == "5 minutes ago")
        #expect(text(date(2026, 12, 3, 11, 0)).relative == "2 hours ago")
    }

    @Test func yesterdayAndWeeks() {
        #expect(text(date(2026, 12, 2, 9, 30)).relative == "Yesterday")
        #expect(text(date(2026, 11, 12, 13, 0)).relative == "3 weeks ago")
    }

    @Test func todayShowsOnlyTheTime() {
        #expect(text(date(2026, 12, 3, 1, 6)).absolute == "1:06 AM")
    }

    @Test func thisYearShowsDayMonthAndTime() {
        #expect(text(date(2026, 3, 14, 15, 9)).absolute == "Mar 14 at 3:09 PM")
    }

    @Test func otherYearsShowTheYear() {
        #expect(text(date(2025, 3, 14, 15, 9)).absolute == "Mar 14, 2025 at 3:09 PM")
    }

    @Test func absoluteUsesTheCalendarsTimeZone() {
        // 23:30 UTC on 2 Dec is 01:30 on 3 Dec in +02:00, which is today.
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let instant = utc.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: 23, minute: 30))!
        #expect(text(instant).absolute == "1:30 AM")
    }
}
