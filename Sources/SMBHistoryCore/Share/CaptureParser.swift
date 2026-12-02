import Foundation

/// Parses `smbutil snapshot -m <path> -f Json` output.
public enum CaptureParser {
    /// Newest first, identical tokens combined, malformed tokens skipped.
    public static func parse(_ json: Data) throws -> [Capture] {
        guard let top = try? JSONSerialization.jsonObject(with: json) as? [String: Any] else {
            throw HistoryError.failed("smbutil returned unreadable snapshot data.")
        }
        var byToken: [String: Capture] = [:]
        for case let listing as [String: Any] in top.values {
            for case let item as [String: Any] in listing.values {
                guard let token = item["GMT"] as? String, let date = date(fromToken: token) else { continue }
                byToken[token] = Capture(token: token, date: date)
            }
        }
        return byToken.values.sorted { $0 > $1 }
    }

    private static let tokenPattern = #/@GMT-(\d{4})\.(\d{2})\.(\d{2})-(\d{2})\.(\d{2})\.(\d{2})/#

    private static func date(fromToken token: String) -> Date? {
        guard let m = token.wholeMatch(of: tokenPattern) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let parts = DateComponents(
            calendar: calendar, timeZone: calendar.timeZone,
            year: Int(m.1), month: Int(m.2), day: Int(m.3),
            hour: Int(m.4), minute: Int(m.5), second: Int(m.6))
        return parts.isValidDate ? parts.date : nil
    }
}
