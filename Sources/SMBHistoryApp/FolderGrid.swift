import AppKit
import QuickLook
import SMBHistoryCore
import SwiftUI

/// A folder's contents as of the picked date, as Finder's icon view: AppKit's collection view, whose own
/// selection (click, Command, Shift, dragging a rectangle, the arrow keys) is the selection.
struct FolderGrid: View {
    let model: ItemModel
    @State private var previewURL: URL?

    var body: some View {
        let screen = model.shown
        // Updated each minute, so "Deleted 9 min. ago" keeps time.
        TimelineView(.everyMinute) { _ in
            IconCollection(
                model: model, screenID: screen.id, items: screen.items, selection: screen.selection,
                minute: Int(Date().timeIntervalSinceReferenceDate / 60), preview: $previewURL)
        }
        .quickLookPreview($previewURL, in: screen.selectedItems.map(\.entry.url))
    }
}

private struct IconCollection: NSViewRepresentable {
    let model: ItemModel
    let screenID: Screen.ID
    let items: [FolderItem]
    let selection: Set<String>
    /// The minute it is: when it moves on, the items that say how long ago are drawn again.
    let minute: Int
    let preview: Binding<URL?>

    func makeCoordinator() -> Coordinator { Coordinator(model: model, preview: preview) }

    func makeNSView(context: Context) -> NSScrollView {
        let layout = NSCollectionViewFlowLayout()
        layout.itemSize = IconCell.size
        layout.sectionInset = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        layout.minimumInteritemSpacing = 12
        layout.minimumLineSpacing = 4

        let collection = IconCollectionView()
        collection.collectionViewLayout = layout
        collection.isSelectable = true
        collection.allowsMultipleSelection = true
        collection.allowsEmptySelection = true
        collection.backgroundColors = [.clear]
        collection.register(IconCell.self, forItemWithIdentifier: IconCell.identifier)
        collection.delegate = context.coordinator
        collection.coordinator = context.coordinator
        collection.setAccessibilityLabel("Contents")
        context.coordinator.attach(to: collection)

        let doubleClick = NSClickGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleClicked(_:)))
        doubleClick.numberOfClicksRequired = 2
        doubleClick.delaysPrimaryMouseButtonEvents = false
        collection.addGestureRecognizer(doubleClick)

        let scroll = NSScrollView()
        scroll.documentView = collection
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.show(items, selection: selection, screenID: screenID, minute: minute)
    }

    @MainActor
    final class Coordinator: NSObject, NSCollectionViewDelegate {
        let model: ItemModel
        let preview: Binding<URL?>
        private weak var collection: NSCollectionView?
        private var source: NSCollectionViewDiffableDataSource<Int, String>?
        private var items: [String: FolderItem] = [:]
        private var order: [String] = []
        private var screenID: Screen.ID?
        private var minute = 0
        /// Set while this pushes the model's selection into the view, so the view's echo is not sent back.
        private var isApplying = false

        init(model: ItemModel, preview: Binding<URL?>) {
            self.model = model
            self.preview = preview
        }

        func attach(to collection: NSCollectionView) {
            self.collection = collection
            source = NSCollectionViewDiffableDataSource<Int, String>(collectionView: collection) { [weak self] collection, indexPath, id in
                let cell = collection.makeItem(withIdentifier: IconCell.identifier, for: indexPath)
                if let self, let item = self.items[id] {
                    (cell as? IconCell)?.show(
                        item, calendar: self.model.calendar,
                        select: { [weak self] in self?.model.select([id]) },
                        activate: { [weak self] in
                            guard let self else { return }
                            FolderItemLook.activate(item, in: self.model, preview: self.preview)
                        })
                }
                return cell
            }
        }

        /// Brings the view in line with the model: the items, only what differs among them, then the selection.
        func show(_ shown: [FolderItem], selection: Set<String>, screenID: Screen.ID, minute: Int) {
            guard let collection, let source else { return }
            let ticked = minute != self.minute
            self.minute = minute
            let changed = shown.filter { items[$0.id] != nil && (items[$0.id] != $0 || ticked && $0.deletedAt != nil) }.map(\.id)
            let ids = shown.map(\.id)
            items = Dictionary(shown.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            isApplying = true
            defer { isApplying = false }
            if ids != order || !changed.isEmpty {
                order = ids
                var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
                snapshot.appendSections([0])
                snapshot.appendItems(ids)
                snapshot.reloadItems(changed)
                // Another folder is another list, not this one rearranged.
                source.apply(snapshot, animatingDifferences: self.screenID == screenID)
            }
            let paths = Set(ids.enumerated().filter { selection.contains($0.element) }.map { IndexPath(item: $0.offset, section: 0) })
            if collection.selectionIndexPaths != paths { collection.selectionIndexPaths = paths }
            if self.screenID != screenID {
                self.screenID = screenID
                // The keys go to the folder's contents as soon as it shows.
                DispatchQueue.main.async { collection.window?.makeFirstResponder(collection) }
            }
        }

        private func item(at indexPath: IndexPath) -> FolderItem? {
            order.indices.contains(indexPath.item) ? items[order[indexPath.item]] : nil
        }

        private func selectionChanged(in collection: NSCollectionView) {
            guard !isApplying else { return }
            model.select(Set(collection.selectionIndexPaths.compactMap { item(at: $0)?.id }))
        }

        func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
            selectionChanged(in: collectionView)
        }

        func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
            selectionChanged(in: collectionView)
        }

        @objc func doubleClicked(_ recognizer: NSClickGestureRecognizer) {
            guard let collection, let indexPath = collection.indexPathForItem(at: recognizer.location(in: collection)),
                let item = item(at: indexPath)
            else { return }
            FolderItemLook.activate(item, in: model, preview: preview)
        }

        /// Return: opens the first selected item.
        func activateSelection() {
            if let first = model.shown.selectedItems.first { FolderItemLook.activate(first, in: model, preview: preview) }
        }

        /// Space: Quick Look of the selection, or closes it.
        func togglePreview() {
            FolderItemLook.togglePreview(of: model.shown.selectedItems.map(\.entry), in: model, preview: preview)
        }

        /// The menu for a right-click at `point`: on an item outside the selection, for that item alone.
        func menu(at point: NSPoint) -> NSMenu? {
            guard let collection, let indexPath = collection.indexPathForItem(at: point), let item = item(at: indexPath) else { return nil }
            // As in Finder, the click moves the selection to an item outside it, so what the menu is about shows.
            if !model.shown.selection.contains(item.id) { model.select([item.id]) }
            let entries = FolderItemMenu.entries(model: model, ids: model.shown.selection, preview: preview)
            guard !entries.isEmpty else { return nil }
            let menu = NSMenu()
            menu.autoenablesItems = false
            for entry in entries {
                guard let title = entry.title else {
                    menu.addItem(.separator())
                    continue
                }
                let menuItem = ActionMenuItem(title: title, action: #selector(ActionMenuItem.runWork(_:)), keyEquivalent: "")
                menuItem.target = menuItem
                menuItem.work = entry.action
                menuItem.isEnabled = entry.isEnabled
                menu.addItem(menuItem)
            }
            return menu
        }
    }
}

/// A menu item that runs a closure.
private final class ActionMenuItem: NSMenuItem {
    var work: (@MainActor () -> Void)?

    // Not `perform(_:)`: that name is NSObject's own, and the selector would be its, not this.
    @MainActor @objc func runWork(_ sender: Any?) { work?() }
}

/// The collection view, with the three things Finder's icon view adds to it: Return opens, Space previews,
/// and a right-click has a menu.
private final class IconCollectionView: NSCollectionView {
    weak var coordinator: IconCollection.Coordinator?

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76: coordinator?.activateSelection()
        case 49: coordinator?.togglePreview()
        default: super.keyDown(with: event)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        coordinator?.menu(at: convert(event.locationInWindow, from: nil))
    }
}

/// One item: its icon, its name on up to two lines, and what a deleted item says under it.
private final class IconCell: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("IconCell")
    static let size = NSSize(width: 96, height: 116)

    private let icon = NSImageView()
    private let name = NSTextField(wrappingLabelWithString: "")
    private let caption = NSTextField(labelWithString: "")
    private let backdrop = NSBox()
    private var isDimmed = false

    override func loadView() {
        backdrop.boxType = .custom
        backdrop.borderWidth = 0
        backdrop.cornerRadius = 8
        backdrop.isTransparent = true
        backdrop.translatesAutoresizingMaskIntoConstraints = false

        icon.imageScaling = .scaleProportionallyUpOrDown
        name.font = .preferredFont(forTextStyle: .callout)
        name.alignment = .center
        // Two lines, the second cut short when the name is longer; a truncating mode would keep it to one.
        // A wrapping label is selectable as made; a click is for the item, not its text.
        name.isSelectable = false
        name.maximumNumberOfLines = 2
        name.lineBreakMode = .byWordWrapping
        name.cell?.truncatesLastVisibleLine = true
        caption.font = .preferredFont(forTextStyle: .caption1)
        caption.alignment = .center
        caption.lineBreakMode = .byTruncatingTail

        let stack = NSStackView(views: [icon, name, caption])
        stack.orientation = .vertical
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false

        let root = IconCellView()
        root.addSubview(backdrop)
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 56),
            icon.heightAnchor.constraint(equalToConstant: 56),
            name.widthAnchor.constraint(equalToConstant: Self.size.width - 8),
            caption.widthAnchor.constraint(equalToConstant: Self.size.width - 8),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 6),
            stack.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            backdrop.topAnchor.constraint(equalTo: root.topAnchor),
            backdrop.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            backdrop.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            backdrop.bottomAnchor.constraint(equalTo: stack.bottomAnchor, constant: 6),
        ])
        view = root
    }

    override var isSelected: Bool {
        didSet { applySelection() }
    }

    override var highlightState: NSCollectionViewItem.HighlightState {
        didSet { applySelection() }
    }

    /// `select` and `activate` are what VoiceOver's press and its "Open" (for a deleted item "Preview") do.
    func show(_ item: FolderItem, calendar: Calendar, select: @escaping () -> Void, activate: @escaping () -> Void) {
        let now = Date()
        if let root = view as? IconCellView {
            root.press = select
            root.setAccessibilityCustomActions([
                NSAccessibilityCustomAction(name: item.isDeleted ? "Preview" : "Open") {
                    activate()
                    return true
                },
            ])
        }
        isDimmed = item.isDimmed
        icon.image = FolderItemLook.icon(for: item.entry)
        icon.alphaValue = isDimmed ? 0.5 : 1
        // A deleted item's name steps down to secondary and its caption to tertiary, so the caption never
        // reads stronger than the name above it.
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byWordWrapping
        let title = NSMutableAttributedString()
        // "Changed" is a dot before the name, as the system marks an app that was updated; the list has the
        // same dot. Only "Deleted" is said in words under it.
        if item.differsFromNow {
            let dot = NSTextAttachment()
            dot.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(paletteColors: [.controlAccentColor]))
            dot.bounds = CGRect(x: 0, y: 1, width: 7, height: 7)
            title.append(NSAttributedString(attachment: dot))
            title.append(NSAttributedString(string: " "))
        }
        title.append(NSAttributedString(string: item.name))
        title.addAttributes(
            [
                .font: NSFont.preferredFont(forTextStyle: .callout),
                .foregroundColor: isDimmed ? NSColor.secondaryLabelColor : NSColor.labelColor,
                .paragraphStyle: style,
            ], range: NSRange(location: 0, length: title.length))
        name.attributedStringValue = title
        let text = item.differsFromNow ? nil : item.caption(now: now, locale: .current)
        caption.stringValue = text ?? ""
        caption.isHidden = text == nil
        caption.textColor = isDimmed ? .tertiaryLabelColor : .secondaryLabelColor
        view.toolTip = item.tooltip(now: now, calendar: calendar, locale: .current)
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.button)
        view.setAccessibilityLabel(item.label(now: now, locale: .current))
        applySelection()
    }

    private func applySelection() {
        let on = isSelected || highlightState == .forSelection
        backdrop.isTransparent = !on
        backdrop.fillColor = NSColor.selectedContentBackgroundColor.withAlphaComponent(0.3)
        view.setAccessibilitySelected(isSelected)
    }
}

/// A cell's view: to accessibility a button whose press selects the item, as a click does.
private final class IconCellView: NSView {
    var press: (() -> Void)?

    override func accessibilityPerformPress() -> Bool {
        press?()
        return press != nil
    }
}
