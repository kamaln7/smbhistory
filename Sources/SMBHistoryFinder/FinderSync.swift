import Cocoa
import FinderSync

/// Adds "Show Earlier Versions…" to Finder's context menu on SMB volumes and hands the click to the app.
final class FinderSync: FIFinderSync {
    override init() {
        super.init()
        refreshVolumes()
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            center.addObserver(self, selector: #selector(refreshVolumes), name: name, object: nil)
        }
    }

    @objc private func refreshVolumes() {
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeURLForRemountingKey]) ?? []
        FIFinderSyncController.default().directoryURLs = Set(volumes.filter {
            (try? $0.resourceValues(forKeys: [.volumeURLForRemountingKey]).volumeURLForRemounting)?.scheme == "smb"
        })
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu {
        let menu = NSMenu(title: "")
        let item = menu.addItem(withTitle: "Show Earlier Versions…", action: #selector(browseHistory(_:)), keyEquivalent: "")
        // Finder receives the image as pixels, so a template symbol arrives black in both appearances. The
        // symbol is given the menu's tone for the system appearance through its own configuration.
        let isDark = NSApplication.shared.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let configuration = NSImage.SymbolConfiguration(textStyle: .body, scale: .small)
            .applying(NSImage.SymbolConfiguration(paletteColors: [isDark ? .white : .black]))
        item.image = NSImage(systemSymbolName: "clock.arrow.circlepath", accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
        return menu
    }

    @objc private func browseHistory(_ sender: Any?) {
        let controller = FIFinderSyncController.default()
        guard let target = controller.targetedURL() else { return }
        NSWorkspace.shared.open(Handoff(target: target, items: controller.selectedItemURLs() ?? []).url)
    }
}
