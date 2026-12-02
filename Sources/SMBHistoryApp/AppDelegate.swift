import AppKit
import LetsMove
import SMBHistoryCore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var windows: [ItemWindowController] = []
    private var chooser: NSWindow?
    /// Set as soon as something is asked to open, so the chooser is not shown while the item's window is on its way.
    private var openedAnything = false
    private var signalSources: [DispatchSourceSignal] = []
    /// Stale mounts and clipboard folders of an earlier run go first: later ones must not be mistaken for them.
    private var staleCleanup: Task<Void, Never>?

    // MARK: Lifecycle

    func applicationWillFinishLaunching(_ notification: Notification) {
        // A copy opened from Downloads or a disk image offers to move itself into Applications, and starts
        // again from there: macOS registers the Finder extension from where the app runs. Not for a bare
        // binary, nor for a build driven in the background.
        if Bundle.main.bundleURL.pathExtension == "app", !UserDefaults.standard.bool(forKey: "StayInBackground") {
            PFMoveToApplicationsFolderIfNecessary()
        }
        staleCleanup = Task {
            await MountPool.removeStaleMounts(in: ShareBackend.defaultMountBase)
            ClipboardFolders.removeAll()
        }
        NSApp.mainMenu = MainMenu.make(target: self)
        for number in [SIGTERM, SIGINT] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { NSApp.terminate(nil) }
            source.resume()
            signalSources.append(source)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let argument = Self.commandLineItem() {
            if let url = URL(string: argument), url.scheme == Handoff.scheme {
                open(handoff: url)
            } else {
                open(URL(fileURLWithPath: argument))
            }
        } else if !openedAnything {
            showChooser()
        }
        // `-StayInBackground YES` on the command line lets the app be driven and captured without taking focus.
        if !UserDefaults.standard.bool(forKey: "StayInBackground") { NSApp.activate() }
        FinderSetup.offerIfNeeded()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if url.isFileURL { open(url) } else { open(handoff: url) }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag, windows.isEmpty { showChooser() }
        return true
    }

    /// The app is its windows: with the last one closed it leaves the Dock too.
    /// Not while it is moving itself into Applications: that closes its only window on the way.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { !PFMoveIsInProgress() }

    @objc func showFinderExtensionSettings(_ sender: Any?) { FinderSetup.showSettings() }

    /// Quitting waits, with the main thread blocked, until every backend has unmounted: a deferred reply
    /// (`.terminateLater`) would run in a run-loop mode that never services the main actor.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let closing = windows.map { $0.shutdown() }
        guard !closing.isEmpty else { return .terminateNow }
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            for task in closing { await task.value }
            done.signal()
        }
        done.wait()
        return .terminateNow
    }

    /// The first argument that is not a `-Key value` pair: a path or a handoff URL.
    private static func commandLineItem() -> String? {
        var previous = ""
        for argument in CommandLine.arguments.dropFirst() {
            defer { previous = argument }
            if !argument.hasPrefix("-"), !previous.hasPrefix("-") { return argument }
        }
        return nil
    }

    // MARK: Opening

    private func open(handoff url: URL) {
        guard let handoff = Handoff(url: url) else {
            alert("This link can't be opened.")
            return
        }
        let destination = handoff.destination
        if destination.selection.isEmpty {
            open(destination.folder)
        } else {
            for name in destination.selection { open(destination.folder.appendingPathComponent(name)) }
        }
    }

    /// Opens a window for the file or folder at `url`.
    private func open(_ url: URL) {
        openedAnything = true
        Task {
            await staleCleanup?.value
            do {
                let (share, relativePath) = try ShareResolver.resolve(url)
                let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? url.hasDirectoryPath
                let backend = ShareBackend(share: share, logins: KeychainLogins())
                let model = ItemModel(backend: backend, share: share, relativePath: relativePath, isDirectory: isDirectory)
                let controller = ItemWindowController(model: model, backend: backend) { closed in
                    self.windows.removeAll { $0 === closed }
                }
                windows.append(controller)
                controller.show()
                chooser?.close()
                chooser = nil
            } catch HistoryError.notOnSMBShare {
                alert("This isn't on a network drive.")
            } catch {
                alert(error.localizedDescription)
            }
        }
    }

    private func showChooser() {
        if let chooser {
            chooser.makeKeyAndOrderFront(nil)
            return
        }
        let view = ChooserView(
            open: { [weak self] url in self?.open(url) },
            choose: { [weak self] in self?.chooseItem() })
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        // Named for the Window menu and VoiceOver; the bar itself stays bare.
        window.title = "SMB History"
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.center()
        window.makeKeyAndOrderFront(nil)
        chooser = window
    }

    private func chooseItem() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        open(url)
    }

    private func alert(_ message: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.runModal()
    }

    // MARK: Menu actions

    @objc func openDocument(_ sender: Any?) { chooseItem() }
}
