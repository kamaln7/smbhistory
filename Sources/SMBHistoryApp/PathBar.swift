import AppKit
import SMBHistoryCore
import SwiftUI
import UniformTypeIdentifiers

/// Finder's path bar for the item on show: the share, then each folder down to the item. Clicking a folder
/// above the item opens it.
struct PathBar: NSViewRepresentable {
    let segments: [PathSegment]
    let shareIcon: NSImage
    let open: (PathSegment) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSPathControl {
        let control = NSPathControl()
        control.pathStyle = .standard
        control.isEditable = false
        control.lineBreakMode = .byTruncatingMiddle
        // It is a title, not a field: it takes no keyboard focus and so draws no focus ring.
        control.focusRingType = .none
        control.refusesFirstResponder = true
        control.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        control.target = context.coordinator
        control.action = #selector(Coordinator.clicked(_:))
        control.setAccessibilityLabel("Location")
        control.toolTip = "Where this is"
        return control
    }

    func updateNSView(_ control: NSPathControl, context: Context) {
        context.coordinator.open = open
        // Every change to the model reaches here; the control is only touched when the path differs.
        guard segments != context.coordinator.segments else { return }
        context.coordinator.segments = segments
        control.pathItems = segments.enumerated().map { index, segment in
            let item = NSPathControlItem()
            item.title = segment.name
            // What is gone from the share is dimmed, as a disabled label is.
            if !segment.existsNow {
                // The control's own font, or the title is measured in another one and clipped.
                item.attributedTitle = NSAttributedString(string: segment.name, attributes: [
                    .foregroundColor: NSColor.secondaryLabelColor,
                    .font: control.font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize),
                ])
            }
            item.image = index == 0 ? shareIcon : Self.icon(for: segment)
            return item
        }
        control.invalidateIntrinsicContentSize()
    }

    /// Its natural width, or less when offered less, so the control truncates its own middle segments.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSPathControl, context: Context) -> CGSize? {
        let natural = nsView.fittingSize.width
        return CGSize(width: min(proposal.width ?? natural, natural), height: 24)
    }

    /// The system icon of the mounted share, read once per share.
    @MainActor private static var shareIcons: [URL: NSImage] = [:]

    @MainActor static func icon(of share: Share) -> NSImage {
        if let cached = shareIcons[share.mountURL] { return cached }
        let icon = NSWorkspace.shared.icon(forFile: share.mountURL.path)
        shareIcons[share.mountURL] = icon
        return icon
    }

    /// The system icon for the kind of item, chosen from its name so nothing on the share is read for it.
    private static func icon(for segment: PathSegment) -> NSImage {
        let type = segment.isDirectory ? UTType.folder : UTType(filenameExtension: (segment.name as NSString).pathExtension) ?? .data
        return NSWorkspace.shared.icon(for: type)
    }

    @MainActor
    final class Coordinator: NSObject {
        var segments: [PathSegment] = []
        var open: (PathSegment) -> Void = { _ in }

        @objc func clicked(_ control: NSPathControl) {
            guard let clicked = control.clickedPathItem, let index = control.pathItems.firstIndex(of: clicked),
                  segments.indices.contains(index), index < segments.count - 1 else { return }
            open(segments[index])
        }
    }
}
