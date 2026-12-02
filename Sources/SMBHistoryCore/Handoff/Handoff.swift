import Foundation

/// What the Finder extension hands to the app: the folder Finder shows and the selected items.
/// Compiled directly into the extension, so it may use Foundation only.
public struct Handoff: Equatable, Sendable {
    public static let scheme = "smbhistory"

    /// The folder Finder is showing.
    public let target: URL
    /// The selected items; for a background click Finder passes the folder itself.
    public let items: [URL]

    public init(target: URL, items: [URL]) {
        self.target = target
        self.items = items
    }

    /// `smbhistory://open?target=<path>&item=<path>&item=<path>`
    public var url: URL {
        var query = ["target=" + Self.encode(target.path)]
        query += items.map { "item=" + Self.encode($0.path) }
        var components = URLComponents()
        components.scheme = Self.scheme
        components.host = "open"
        components.percentEncodedQuery = query.joined(separator: "&")
        return components.url!
    }

    /// Nil for any other scheme or host, or a missing target.
    public init?(url: URL) {
        guard url.scheme == Self.scheme, url.host == "open",
              let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQuery
        else { return nil }
        var target: URL?
        var items: [URL] = []
        for pair in query.split(separator: "&") {
            guard let eq = pair.firstIndex(of: "="),
                  let value = pair[pair.index(after: eq)...].removingPercentEncoding else { continue }
            switch pair[..<eq] {
            case "target": target = URL(fileURLWithPath: value)
            case "item": items.append(URL(fileURLWithPath: value))
            default: break
            }
        }
        guard let target else { return nil }
        self.init(target: target, items: items)
    }

    /// The folder to open and the names to select in it. A lone selected folder, the target
    /// itself, or no items open that folder with nothing selected; otherwise the items are
    /// selected in the target.
    public var destination: (folder: URL, selection: [String]) {
        let targetPath = target.standardizedFileURL.path
        let others = items.filter { $0.standardizedFileURL.path != targetPath }
        if others.count == 1, Self.isDirectory(others[0]) { return (others[0], []) }
        return (target, others.map(\.lastPathComponent))
    }

    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~/")

    private static func encode(_ path: String) -> String {
        path.addingPercentEncoding(withAllowedCharacters: unreserved)!
    }

    private static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? url.hasDirectoryPath
    }
}
