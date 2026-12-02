import Foundation

public enum RestoreNaming {
    /// "name (Restored 2026-12-02 21.00.03).ext" in `timeZone`; a name without extension gets no dot; only the last extension counts.
    public static func restoredName(for original: String, date: Date, timeZone: TimeZone = .current) -> String {
        let (stem, ext) = split(original)
        return "\(stem) (Restored \(stamp(date, timeZone)))\(ext)"
    }

    /// `original` if nothing in `folder` has that name (compared case-insensitively), else restoredName; if that is taken too, append " 2", " 3", … before the extension. `alsoTaken` holds lowercased names that count as taken though they are not in `folder` yet: the ones an earlier copy of the same batch has been given.
    public static func suggestedName(
        for original: String, date: Date, in folder: URL, timeZone: TimeZone = .current, alsoTaken: Set<String> = []
    ) -> String {
        var taken = Set(((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).map { $0.lowercased() })
        taken.formUnion(alsoTaken)
        if !taken.contains(original.lowercased()) { return original }
        let restored = restoredName(for: original, date: date, timeZone: timeZone)
        if !taken.contains(restored.lowercased()) { return restored }
        let (stem, ext) = split(restored)
        var n = 2
        while taken.contains("\(stem) \(n)\(ext)".lowercased()) { n += 1 }
        return "\(stem) \(n)\(ext)"
    }

    /// Splits at the last dot; a leading dot or a trailing dot is not an extension. The extension keeps its dot.
    private static func split(_ name: String) -> (stem: String, ext: String) {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex, name.index(after: dot) != name.endIndex else {
            return (name, "")
        }
        return (String(name[..<dot]), String(name[dot...]))
    }

    private static func stamp(_ date: Date, _ timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return formatter.string(from: date)
    }
}
