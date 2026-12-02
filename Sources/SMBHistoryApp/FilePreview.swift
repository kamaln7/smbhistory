import QuickLookUI
import SwiftUI

/// An inline Quick Look preview of one file. Quick Look draws its own placeholder for what it cannot show.
///
/// It is one view for as long as the window shows a file: another date only changes its item. With no file
/// (yet) it leaves what it shows as it is. Quick Look closes the view with its window; closing it a second time aborts.
struct FilePreview: NSViewRepresentable {
    let url: URL?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal)!
        view.setAccessibilityLabel("Preview")
        view.toolTip = "Preview"
        return view
    }

    func updateNSView(_ view: QLPreviewView, context: Context) {
        // Compared here, not through the view: it hands back its own wrapper, and reloading on every update flashes.
        guard let url, url != context.coordinator.url else { return }
        context.coordinator.url = url
        view.previewItem = url as NSURL
    }

    final class Coordinator {
        var url: URL?
    }
}
