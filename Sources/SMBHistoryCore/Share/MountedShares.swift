import Foundation

/// The SMB shares mounted where the user can see them: what Finder lists as network drives. The hidden mounts
/// the app makes for earlier dates are not among them.
public enum MountedShares {
    public struct Drive: Identifiable, Hashable, Sendable {
        public let url: URL
        public let name: String
        /// The server it is on, as its address names it.
        public let server: String

        public var id: URL { url }
    }

    public static func list() -> [Drive] {
        let keys: [URLResourceKey] = [.volumeURLForRemountingKey, .volumeLocalizedNameKey]
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        return volumes.compactMap { url -> Drive? in
            guard let values = try? url.resourceValues(forKeys: Set(keys)), let remount = values.volumeURLForRemounting,
                remount.scheme == "smb"
            else { return nil }
            return Drive(url: url, name: values.volumeLocalizedName ?? url.lastPathComponent, server: serverName(remount.host() ?? ""))
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// "nas" for "nas._smb._tcp.local" and "nas.local"; an address or a longer name as it is.
    static func serverName(_ host: String) -> String {
        for suffix in ["._smb._tcp.local", ".local"] where host.hasSuffix(suffix) { return String(host.dropLast(suffix.count)) }
        return host
    }
}
