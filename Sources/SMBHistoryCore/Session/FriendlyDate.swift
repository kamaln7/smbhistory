import Foundation

/// The date wording of the window, in friendly words.
public enum FriendlyDate {
    /// The day: "Today", "Yesterday", otherwise weekday, month and day in the locale's order ("Wednesday, Aug 4"),
    /// with the year when it is not this year ("Wednesday, Aug 4, 2025").
    public static func day(_ date: Date, now: Date, calendar: Calendar, locale: Locale) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        let text: String
        switch days {
        case 0...1:
            let formatter = RelativeDateTimeFormatter()
            formatter.calendar = calendar
            formatter.locale = locale
            formatter.dateTimeStyle = .named
            formatter.unitsStyle = .full
            text = formatter.localizedString(from: DateComponents(day: -days))
        default:
            let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
            text = format(date, template: sameYear ? "EEEEMMMd" : "EEEEMMMdy", calendar: calendar, locale: locale)
        }
        return text.prefix(1).uppercased(with: locale) + text.dropFirst()
    }

    /// The time of day: "2:00 AM".
    public static func time(_ date: Date, calendar: Calendar, locale: Locale) -> String {
        format(date, template: "jmm", calendar: calendar, locale: locale)
    }

    /// The day and the time: "Yesterday, 5:45 PM", for what has to stand on its own.
    public static func full(_ date: Date, now: Date, calendar: Calendar, locale: Locale) -> String {
        "\(day(date, now: now, calendar: calendar, locale: locale)), \(time(date, calendar: calendar, locale: locale))"
    }

    /// Finder's Date Modified column: "Today at 4:14 AM", "Yesterday at 9:00 PM", otherwise the date in the
    /// locale's medium style with the time ("Dec 2, 2026 at 10:06 PM").
    public static func modified(_ date: Date, now: Date, calendar: Calendar, locale: Locale) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if days == 0 || days == 1 {
            return "\(day(date, now: now, calendar: calendar, locale: locale)) at \(time(date, calendar: calendar, locale: locale))"
        }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = locale
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    private static func format(_ date: Date, template: String, calendar: Calendar, locale: Locale) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = locale
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter.string(from: date)
    }
}
