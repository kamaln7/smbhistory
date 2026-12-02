import AppKit
import FinderSync

/// The step only the user can take: switching the app's Finder extension on. macOS registers the extension
/// when the app is first opened and leaves turning it on to System Settings; the app can ask whether it is
/// on and open the right page, nothing more.
@MainActor
enum FinderSetup {
    private static let declinedKey = "finderExtensionOfferDeclined"

    /// Asks once per launch while the extension is off, until the user says not to ask again. The app works
    /// without it: a file can always be chosen in the app.
    static func offerIfNeeded() {
        guard !FIFinderSyncController.isExtensionEnabled, !UserDefaults.standard.bool(forKey: declinedKey) else { return }
        let alert = NSAlert()
        alert.messageText = "Turn on SMB History in Finder"
        alert.informativeText = "It adds “Show Earlier Versions…” to Finder’s right-click menu."
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Not Now")
        alert.showsSuppressionButton = true
        let answer = alert.runModal()
        if alert.suppressionButton?.state == .on { UserDefaults.standard.set(true, forKey: declinedKey) }
        if answer == .alertFirstButtonReturn { showSettings() }
    }

    static func showSettings() {
        FIFinderSyncController.showExtensionManagementInterface()
    }
}
