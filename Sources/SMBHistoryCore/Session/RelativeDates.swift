import Foundation

/// A date shown relative first, with the absolute date and time beside it.
public struct DateText: Hashable, Sendable {
    public let relative: String
    public let absolute: String

    public init(relative: String, absolute: String) {
        self.relative = relative
        self.absolute = absolute
    }
}

public enum RelativeDates {
    public static func text(
        for date: Date,
        relativeTo now: Date = Date(),
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> DateText {
        DateText(
            relative: relative(date, now: now, calendar: calendar, locale: locale),
            absolute: absolute(date, now: now, calendar: calendar, locale: locale)
        )
    }

    private static func relative(_ date: Date, now: Date, calendar: Calendar, locale: Locale) -> String {
        if abs(now.timeIntervalSince(date)) < 60 { return "Just now" }
        let formatter = RelativeDateTimeFormatter()
        formatter.calendar = calendar
        formatter.locale = locale
        formatter.unitsStyle = .full
        formatter.dateTimeStyle = .named
        let text = formatter.localizedString(for: date, relativeTo: now)
        return text.prefix(1).uppercased(with: locale) + text.dropFirst()
    }

    private static func absolute(_ date: Date, now: Date, calendar: Calendar, locale: Locale) -> String {
        let template: String
        if calendar.isDate(date, inSameDayAs: now) {
            template = "jmm"
        } else if calendar.component(.year, from: date) == calendar.component(.year, from: now) {
            template = "dMMMjmm"
        } else {
            template = "dMMMyjmm"
        }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = locale
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter.string(from: date)
    }
}
