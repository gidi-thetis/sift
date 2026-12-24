import AppKit
import QuickLookThumbnailing
import SiftCore

// MARK: - Item

final class GridItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("GridItem")

    private let background = NSView()
    private let thumb = NSImageView()
    private let label = NSTextField(wrappingLabelWithString: "")
    private var request: ThumbnailProvider.Ticket?
    private var representedURL: URL?
    private var iconSize: CGFloat = 96
    /// True once a real thumbnail (not the file-type icon) is shown.
    private(set) var showsThumbnail = false

    override func loadView() {
        let root = FlippedView()
        background.wantsLayer = true
        background.layer?.cornerRadius = 6
        background.layer?.borderWidth = 1
        thumb.imageScaling = .scaleProportionallyUpOrDown
        thumb.imageAlignment = .alignCenter
        label.alignment = .center
        label.font = .systemFont(ofSize: 11)
        label.maximumNumberOfLines = 2
        label.lineBreakMode = .byWordWrapping
        label.cell?.truncatesLastVisibleLine = true
        root.addSubview(background)
        root.addSubview(thumb)
        root.addSubview(label)
        view = root
        imageView = thumb
        textField = label
        updateSelection()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let b = view.bounds
        background.frame = b.insetBy(dx: 1, dy: 1)
        thumb.frame = NSRect(x: (b.width - iconSize) / 2, y: 6, width: iconSize, height: iconSize)
        label.frame = NSRect(x: 4, y: iconSize + 10, width: b.width - 8, height: b.height - iconSize - 12)
    }

    override var isSelected: Bool { didSet { updateSelection() } }
    override var highlightState: NSCollectionViewItem.HighlightState { didSet { updateSelection() } }

    override func viewDidAppear() {
        super.viewDidAppear()
        updateSelection()
    }

    private func updateSelection() {
        let on = isSelected || highlightState == .forSelection
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            background.layer?.backgroundColor = on ? NSColor.controlAccentColor.withAlphaComponent(0.22).cgColor : nil
            background.layer?.borderColor = on ? NSColor.controlAccentColor.withAlphaComponent(0.65).cgColor
                                               : NSColor.clear.cgColor
        }
    }

    func configure(_ item: FileItem, iconSize: CGFloat, scale: CGFloat) {
        ThumbnailProvider.shared.cancel(request)
        request = nil
        self.iconSize = iconSize
        representedURL = item.url
        label.stringValue = item.name
        view.alphaValue = item.isHidden ? 0.55 : 1
        view.toolTip = item.name
        if let cached = ThumbnailProvider.shared.cached(for: item, pointSize: iconSize) {
            thumb.image = cached
            showsThumbnail = true
        } else {
            thumb.image = IconProvider.icon(for: item)
            showsThumbnail = false
            let url = item.url
            request = ThumbnailProvider.shared.load(for: item, pointSize: iconSize, scale: scale) { [weak self] image in
                guard let self, self.representedURL == url else { return }
                self.thumb.image = image
                self.showsThumbnail = true
            }
        }
        view.needsLayout = true
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        ThumbnailProvider.shared.cancel(request)
        request = nil
        representedURL = nil
        thumb.image = nil
        showsThumbnail = false
    }
}

// MARK: - Collection view

final class FileCollectionView: NSCollectionView {
    weak var controller: GridViewController?

    override func keyDown(with event: NSEvent) {
        if controller?.handleKey(event) == true { return }
        super.keyDown(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        let ip = indexPathForItem(at: convert(event.locationInWindow, from: nil))
        let mods = cleanModifiers(event)
        // Shift-click selects the range from the last clicked item (NSCollectionView would toggle one item).
        if event.clickCount == 1, mods.contains(.shift), let ip,
           controller?.extendSelection(to: ip.item, adding: mods.contains(.command)) == true {
            window?.makeFirstResponder(self)
            return
        }
        let wasSelected = ip.map { selectionIndexPaths.contains($0) } ?? false
        let groupSelected = selectionIndexPaths.count > 1
        controller?.dragStarted = false
        super.mouseDown(with: event) // returns on mouse-up (or once a drag has begun)
        guard let ip else { return }
        if event.clickCount == 2 {
            controller?.doubleClicked(ip.item)
        } else if !mods.contains(.shift) {
            // Clicking one item of a multiple selection selects just it on release, unless the
            // group was dragged (Finder/Explorer behaviour; NSCollectionView keeps the group).
            if mods.isEmpty && wasSelected && groupSelected && controller?.dragStarted == false {
                controller?.selectOnly(ip.item)
            }
            controller?.clicked(ip.item)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        controller?.contextMenu(at: convert(event.locationInWindow, from: nil))
    }

    override func selectAll(_ sender: Any?) {
        super.selectAll(sender)
        controller?.selectionChangedByUser()
    }
}

// MARK: - Controller

final class GridViewController: NSViewController, ContentPane, NSCollectionViewDataSource,
    NSCollectionViewDelegate {
    weak var host: BrowserViewController?
    let collectionView = FileCollectionView()
    private let layout = NSCollectionViewFlowLayout()
    private(set) var items: [FileItem] = []

    /// Keyboard cursor and shift-selection anchor (indexes into `items`).
    private var cursor: Int?
    private var anchor: Int?
    private var typeBuffer = ""
    private var lastTypeTime = Date.distantPast

    var iconSize: CGFloat = 112 {
        didSet {
            guard iconSize != oldValue, isViewLoaded else { return }
            let sel = Set(selectedItems.map(\.url))
            applyItemSize()
            collectionView.reloadData()
            restore(selection: sel)
        }
    }

    var focusView: NSView { collectionView }

    override func loadView() {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder

        layout.minimumInteritemSpacing = 4
        layout.minimumLineSpacing = 6
        layout.sectionInset = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        applyItemSize()

        collectionView.controller = self
        collectionView.collectionViewLayout = layout
        collectionView.isSelectable = true
        collectionView.allowsMultipleSelection = true
        collectionView.allowsEmptySelection = true
        collectionView.backgroundColors = [.controlBackgroundColor]
        collectionView.register(GridItem.self, forItemWithIdentifier: GridItem.identifier)
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.setDraggingSourceOperationMask([.copy, .move, .link, .generic], forLocal: false)
        collectionView.setDraggingSourceOperationMask([.copy, .move, .generic], forLocal: true)
        collectionView.registerForDraggedTypes([.fileURL])

        scroll.documentView = collectionView
        view = scroll
    }

    private func applyItemSize() {
        layout.itemSize = NSSize(width: max(iconSize + 28, 84), height: iconSize + 46)
        layout.invalidateLayout()
    }

    // MARK: ContentPane

    var selectedItems: [FileItem] {
        collectionView.selectionIndexPaths.map(\.item).sorted().compactMap { $0 < items.count ? items[$0] : nil }
    }

    var focusedItem: FileItem? {
        if let cursor, cursor < items.count, collectionView.selectionIndexPaths.contains(IndexPath(item: cursor, section: 0)) {
            return items[cursor]
        }
        return selectedItems.first
    }

    func setItems(_ newItems: [FileItem], selecting: Set<URL>?, reveal: URL?) {
        let keep = selecting ?? Set(selectedItems.map(\.url))
        let cursorURL = focusedItem?.url
        items = newItems
        collectionView.reloadData()
        restore(selection: keep, cursorURL: selecting == nil ? cursorURL : nil)
        if let reveal, let i = items.firstIndex(where: { $0.url == reveal }) {
            scrollTo(i)
        }
    }

    private func restore(selection keep: Set<URL>, cursorURL: URL? = nil) {
        var indexes = Set<IndexPath>()
        if !keep.isEmpty {
            for (i, item) in items.enumerated() where keep.contains(item.url) {
                indexes.insert(IndexPath(item: i, section: 0))
            }
        }
        collectionView.selectionIndexPaths = indexes
        if let cursorURL, let i = items.firstIndex(where: { $0.url == cursorURL }), indexes.contains(IndexPath(item: i, section: 0)) {
            cursor = i
        } else {
            cursor = indexes.map(\.item).min()
        }
        anchor = cursor
    }

    func select(urls: [URL], reveal: Bool) {
        restore(selection: Set(urls))
        if reveal, let c = cursor { scrollTo(c) }
        host?.selectionChanged()
    }

    func scrollToTop() {
        collectionView.scroll(.zero)
    }

    func forwardKey(_ event: NSEvent) {
        _ = handleKey(event)
    }

    func screenRect(for url: URL) -> NSRect? {
        guard let i = items.firstIndex(where: { $0.url == url }),
              let item = collectionView.item(at: IndexPath(item: i, section: 0)),
              let iv = item.imageView, let window = iv.window else { return nil }
        return window.convertToScreen(iv.convert(iv.bounds, to: nil))
    }

    // MARK: Keyboard

    /// Number of items per row, read from the live layout.
    func columnsCount() -> Int {
        guard items.count > 1,
              let first = collectionView.layoutAttributesForItem(at: IndexPath(item: 0, section: 0)) else { return 1 }
        var count = 1
        while count < items.count,
              let a = collectionView.layoutAttributesForItem(at: IndexPath(item: count, section: 0)),
              abs(a.frame.minY - first.frame.minY) < 1 {
            count += 1
        }
        return count
    }

    private func visibleRows() -> Int {
        let h = collectionView.enclosingScrollView?.contentView.bounds.height ?? 400
        return max(1, Int(h / (layout.itemSize.height + layout.minimumLineSpacing)))
    }

    func handleKey(_ event: NSEvent) -> Bool {
        let mods = cleanModifiers(event)
        let shift = mods.contains(.shift)
        let plain = mods.subtracting(.shift).isEmpty
        if plain {
            let move: GridMove?
            switch event.keyCode {
            case 123: move = .left
            case 124: move = .right
            case 125: move = .down
            case 126: move = .up
            case 115: move = .home
            case 119: move = .end
            case 116: move = .pageUp(rows: visibleRows())
            case 121: move = .pageDown(rows: visibleRows())
            default: move = nil
            }
            if let move {
                self.move(move, extend: shift)
                return true
            }
        }
        let action = commonKeyAction(event)
        if action == .quickLook && Date().timeIntervalSince(lastTypeTime) < 1 && !typeBuffer.isEmpty {
            typeSelect(" ")
            return true
        }
        if action != .none, let host {
            return host.perform(action)
        }
        if plain, let chars = event.characters, !chars.isEmpty,
           chars.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value < 0xF700 && $0.value != 0x7F }) {
            typeSelect(chars)
            return true
        }
        return false
    }

    private func move(_ move: GridMove, extend: Bool) {
        let current = cursor ?? collectionView.selectionIndexPaths.map(\.item).max()
        guard let target = GridNavigator.target(from: current, move: move, count: items.count,
                                                columns: columnsCount()) else { return }
        if extend {
            let a = anchor ?? current ?? target
            setSelection(Set(min(a, target)...max(a, target)), cursor: target)
            anchor = a
        } else {
            setSelection([target], cursor: target)
            anchor = target
        }
    }

    private func setSelection(_ indexes: Set<Int>, cursor: Int) {
        collectionView.selectionIndexPaths = Set(indexes.map { IndexPath(item: $0, section: 0) })
        self.cursor = cursor
        scrollTo(cursor)
        host?.selectionChanged()
    }

    private func scrollTo(_ index: Int) {
        guard index < items.count else { return }
        collectionView.scrollToItems(at: [IndexPath(item: index, section: 0)], scrollPosition: .nearestHorizontalEdge)
    }

    /// Explorer-style type-ahead: typing jumps to the next name with that prefix;
    /// repeating one letter cycles through the names starting with it.
    private func typeSelect(_ chars: String) {
        let now = Date()
        if now.timeIntervalSince(lastTypeTime) > 1 { typeBuffer = "" }
        lastTypeTime = now
        typeBuffer += chars.lowercased()
        guard !items.isEmpty else { return }
        let repeating = Set(typeBuffer).count == 1
        let needle = repeating ? String(typeBuffer.first!) : typeBuffer
        let start = (cursor ?? -1) + (repeating ? 1 : 0)
        for offset in 0..<items.count {
            let i = (max(start, 0) + offset) % items.count
            if items[i].name.lowercased().hasPrefix(needle) {
                setSelection([i], cursor: i)
                anchor = i
                return
            }
        }
    }

    // MARK: Mouse

    /// Shift-click: select everything from the anchor (the last plain or ⌘-clicked item) to `index`,
    /// in display order, so ranges continue across rows. ⌘⇧-click adds the range to the selection.
    /// Returns false when there's nothing to extend from (the click then selects just that item).
    func extendSelection(to index: Int, adding: Bool) -> Bool {
        guard index < items.count,
              let from = anchor ?? cursor ?? collectionView.selectionIndexPaths.map(\.item).min(),
              from < items.count else { return false }
        var indexes = Set(min(from, index)...max(from, index))
        if adding { indexes.formUnion(collectionView.selectionIndexPaths.map(\.item)) }
        collectionView.selectionIndexPaths = Set(indexes.map { IndexPath(item: $0, section: 0) })
        cursor = index
        anchor = from
        host?.selectionChanged()
        return true
    }

    /// A plain or ⌘-click: the clicked item becomes the cursor and the anchor for Shift-click and
    /// Shift-arrows, also when it was already selected (NSCollectionView doesn't report that).
    func selectOnly(_ index: Int) {
        guard index < items.count else { return }
        collectionView.selectionIndexPaths = [IndexPath(item: index, section: 0)]
        host?.selectionChanged()
    }

    /// Set when a drag of items begins (so a click on a selected group doesn't collapse it).
    var dragStarted = false

    func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession,
                        willBeginAt screenPoint: NSPoint, forItemsAt indexPaths: Set<IndexPath>) {
        dragStarted = true
    }

    func clicked(_ index: Int) {
        guard index < items.count else { return }
        cursor = index
        anchor = index
    }

    func doubleClicked(_ index: Int) {
        guard index < items.count else { return }
        host?.openSelection(nil)
    }

    func contextMenu(at point: NSPoint) -> NSMenu? {
        if let ip = collectionView.indexPathForItem(at: point) {
            if !collectionView.selectionIndexPaths.contains(ip) {
                setSelection([ip.item], cursor: ip.item)
                anchor = ip.item
            }
        } else if !collectionView.selectionIndexPaths.isEmpty {
            collectionView.selectionIndexPaths = []
            host?.selectionChanged()
        }
        return host?.contextMenu()
    }

    func selectionChangedByUser() {
        host?.selectionChanged()
    }

    // MARK: Data source / delegate

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        items.count
    }

    func collectionView(_ collectionView: NSCollectionView,
                        itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let cell = collectionView.makeItem(withIdentifier: GridItem.identifier, for: indexPath) as! GridItem
        cell.configure(items[indexPath.item], iconSize: iconSize, scale: view.window?.backingScaleFactor ?? 2)
        return cell
    }

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        let clicked = indexPaths.map(\.item).max()
        cursor = clicked
        let shift = NSApp.currentEvent.map { cleanModifiers($0).contains(.shift) } ?? false
        if !shift || anchor == nil { anchor = clicked }
        host?.selectionChanged()
    }

    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
        host?.selectionChanged()
    }

    // Drag out
    func collectionView(_ collectionView: NSCollectionView, canDragItemsAt indexPaths: Set<IndexPath>,
                        with event: NSEvent) -> Bool { true }

    func collectionView(_ collectionView: NSCollectionView,
                        pasteboardWriterForItemAt indexPath: IndexPath) -> NSPasteboardWriting? {
        items[indexPath.item].url as NSURL
    }

    // Drop in
    func collectionView(_ collectionView: NSCollectionView, validateDrop draggingInfo: NSDraggingInfo,
                        proposedIndexPath: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
                        dropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>) -> NSDragOperation {
        guard let host else { return [] }
        let index = proposedIndexPath.pointee.item
        if dropOperation.pointee == .on, index < items.count, items[index].isDirectory {
            return host.dropOperation(for: draggingInfo, into: items[index].url)
        }
        return host.dropOperation(for: draggingInfo, into: host.model.location)
    }

    func collectionView(_ collectionView: NSCollectionView, acceptDrop draggingInfo: NSDraggingInfo,
                        indexPath: IndexPath, dropOperation: NSCollectionView.DropOperation) -> Bool {
        guard let host else { return false }
        let index = indexPath.item
        let target = (dropOperation == .on && index < items.count && items[index].isDirectory)
            ? items[index].url : host.model.location
        return host.performDrop(draggingInfo, into: target)
    }
}
