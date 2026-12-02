import Foundation

/// How the list of a folder is ordered.
public enum FolderSortKey: Sendable {
    case name, dateModified, size, kind
}

extension FolderItem {
    /// The items in list order. Live items come first and the items only the trash holds after all of them,
    /// whatever the sort. Folders come first only when sorting by name, as in the icon grid, in either direction.
    /// Ties fall back to the name, and several deleted copies of one name to the newest deletion first.
    public static func ordered(
        _ items: [FolderItem], by key: FolderSortKey, ascending: Bool, kind: (FolderItem) -> String
    ) -> [FolderItem] {
        func sorted(_ group: [FolderItem], foldersFirst: Bool) -> [FolderItem] {
            group.sorted { a, b in
                if foldersFirst, a.entry.isDirectory != b.entry.isDirectory { return a.entry.isDirectory }
                var order: ComparisonResult
                switch key {
                case .name: order = a.name.localizedStandardCompare(b.name)
                case .dateModified: order = compare(a.entry.modified, b.entry.modified)
                case .size: order = compare(a.entry.size, b.entry.size)
                case .kind: order = kind(a).localizedStandardCompare(kind(b))
                }
                if order != .orderedSame, !ascending { order = order == .orderedAscending ? .orderedDescending : .orderedAscending }
                if order == .orderedSame { order = a.name.localizedStandardCompare(b.name) }
                if order == .orderedSame { return (a.deletedAt ?? .distantPast) > (b.deletedAt ?? .distantPast) }
                return order == .orderedAscending
            }
        }
        return sorted(items.filter { !$0.isDeleted }, foldersFirst: key == .name)
            + sorted(items.filter(\.isDeleted), foldersFirst: false)
    }

    private static func compare<T: Comparable>(_ a: T, _ b: T) -> ComparisonResult {
        a < b ? .orderedAscending : a > b ? .orderedDescending : .orderedSame
    }

    /// What sits under a name: "Deleted" and how long ago, to the minute, for an item only the trash holds ("Deleted" alone when
    /// the server records no time, as for a folder); "Deleted" for an item that has been deleted since the picked
    /// date; "Changed" for one that is still there but was different then; nothing otherwise. The icon grid and
    /// the list say the same thing through this.
    public func caption(now: Date, locale: Locale) -> String? {
        if isDeleted {
            guard let deletedAt else { return "Deleted" }
            // To the minute: seconds would only flicker.
            if now.timeIntervalSince(deletedAt) < 60 { return "Deleted just now" }
            let formatter = RelativeDateTimeFormatter()
            formatter.unitsStyle = .short
            formatter.locale = locale
            return "Deleted " + formatter.localizedString(for: deletedAt, relativeTo: now)
        }
        if noLongerHere { return "Deleted" }
        return differsFromNow ? "Changed" : nil
    }

    /// The name, and for a deleted item the exact time it was deleted; for a changed one, that it has changed.
    public func tooltip(now: Date, calendar: Calendar, locale: Locale) -> String {
        if differsFromNow { return "\(name)\nChanged since then" }
        return deletedAt.map { "\(name)\nDeleted \(FriendlyDate.full($0, now: now, calendar: calendar, locale: locale))" } ?? name
    }

    /// The caption read out with the name.
    public func label(now: Date, locale: Locale) -> String {
        caption(now: now, locale: locale).map { "\(name), \($0)" } ?? name
    }
}

extension VersionItem {
    /// The date the version is known by: "Now", or the whole date ("Today, 4:00 AM").
    public func title(now: Date, calendar: Calendar, locale: Locale) -> String {
        guard let date = version.moment.date else { return "Now" }
        return FriendlyDate.full(date, now: now, calendar: calendar, locale: locale)
    }

    /// What is read out for the row, and what finds it by label: "report.txt, Today, 4:00 AM".
    public func label(now: Date, calendar: Calendar, locale: Locale) -> String {
        "\(name), \(title(now: now, calendar: calendar, locale: locale))"
    }
}
