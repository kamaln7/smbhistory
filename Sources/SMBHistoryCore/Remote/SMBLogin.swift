import Foundation
import Security

/// A user and password for a share's server.
public struct SMBLogin: Sendable {
    public let user: String
    public let password: String

    public init(user: String, password: String) {
        self.user = user
        self.password = password
    }
}

/// Where the app's own connection gets its login from.
public protocol SMBLoginSource: Sendable {
    /// Nil when there is none to use. May block on a system prompt.
    func login(for share: Share) -> SMBLogin?
}

/// The password Finder saved in the login keychain when the share was connected with "Remember this password".
/// The first read makes macOS ask the user to allow it.
public struct KeychainLogins: SMBLoginSource {
    public init() {}

    public func login(for share: Share) -> SMBLogin? {
        var query: [CFString: Any] = [
            kSecClass: kSecClassInternetPassword,
            kSecAttrServer: share.server,
            kSecAttrProtocol: kSecAttrProtocolSMB,
            kSecReturnAttributes: true,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        if let user = share.remountURL.user(percentEncoded: false), !user.isEmpty { query[kSecAttrAccount] = user }
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess,
            let item = found as? [CFString: Any],
            let user = item[kSecAttrAccount] as? String,
            let data = item[kSecValueData] as? Data,
            let password = String(data: data, encoding: .utf8)
        else { return nil }
        return SMBLogin(user: user, password: password)
    }
}
