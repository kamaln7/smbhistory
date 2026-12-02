import AppKit
import Observation
import SMBHistoryCore
import SwiftUI

/// One window for one opened item. Closing it, or quitting, unmounts what the item's backend mounted.
@MainActor
final class ItemWindowController: NSObject, NSWindowDelegate {
    let model: ItemModel
    private(set) var window: NSWindow?
    private let backend: any HistoryBackend
    private let onClosed: (ItemWindowController) -> Void
    private var closing: Task<Void, Never>?
    private static var cascadePoint = NSPoint.zero

    init(model: ItemModel, backend: any HistoryBackend, onClosed: @escaping (ItemWindowController) -> Void) {
        self.model = model
        self.backend = backend
        self.onClosed = onClosed
    }

    func show() {
        let hosting = NSHostingController(rootView: ItemView(model: model))
        hosting.sizingOptions = []
        let window = NSWindow(contentViewController: hosting)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.setContentSize(NSSize(width: 860, height: 520))
        window.contentMinSize = NSSize(width: 560, height: 340)
        window.isReleasedWhenClosed = false
        window.delegate = self
        if Self.cascadePoint == .zero {
            window.center()
            Self.cascadePoint = NSPoint(x: window.frame.minX, y: window.frame.maxY)
        }
        Self.cascadePoint = window.cascadeTopLeft(from: Self.cascadePoint)
        self.window = window
        applyTitle()
        trackTitle()
        window.makeKeyAndOrderFront(nil)
    }

    /// Starts unmounting everything, off the main actor so it also runs while the app is terminating.
    /// Later calls return the same task.
    func shutdown() -> Task<Void, Never> {
        if let closing { return closing }
        model.stop()
        let backend = backend
        let task = Task.detached { await backend.close() }
        closing = task
        return task
    }

    func windowWillClose(_ notification: Notification) {
        let closed = shutdown()
        Task {
            await closed.value
            onClosed(self)
        }
    }

    /// The window is named for the item on show.
    private func applyTitle() {
        window?.title = model.title
    }

    /// Re-arms itself: whenever the screen on show changes, so does the title.
    private func trackTitle() {
        withObservationTracking {
            _ = model.title
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.applyTitle()
                self?.trackTitle()
            }
        }
    }
}
