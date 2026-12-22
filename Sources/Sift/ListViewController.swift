import AppKit
import SiftCore

// MARK: - Header with a filter button on every column

/// Header cell that reserves room on the right for a ▾ (or a filled funnel when the column is filtered).
final class FilterHeaderCell: NSTableHeaderCell {
    static let glyphWidth: CGFloat = 18
    var filterable = true
    var filterActive = false
    private var drawingInterior = false

    static func glyphRect(in cellFrame: NSRect) -> NSRect {
        NSRect(x: cellFrame.maxX - glyphWidth - 2, y: cellFrame.minY, width: glyphWidth, height: cellFrame.height)
    }

    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        guard filterable else {
            super.drawInterior(withFrame: cellFrame, in: controlView)
            return
        }
        var inner = cellFrame
        inner.size.width -= Self.glyphWidth
        drawingInterior = true
        super.drawInterior(withFrame: inner, in: controlView)
        drawingInterior = false

        let name = filterActive ? "line.3.horizontal.decrease.circle.fill" : "chevron.down"
        let colors: [NSColor] = filterActive ? [.white, .controlAccentColor] : [.secondaryLabelColor]
        let config = NSImage.SymbolConfiguration(pointSize: filterActive ? 12 : 9, weight: .semibold)
            .applying(.init(paletteColors: colors))
        guard let img = NSImage(systemSymbolName: name, accessibilityDescription: "Filter")?
            .withSymbolConfiguration(config) else { return }
        let g = Self.glyphRect(in: cellFrame)
        let r = NSRect(x: g.midX - img.size.width / 2, y: g.midY - img.size.height / 2,
                       width: img.size.width, height: img.size.height)
        img.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    override func drawSortIndicator(withFrame cellFrame: NSRect, in controlView: NSView, ascending: Bool, priority: Int) {
        var f = cellFrame
        if filterable && !drawingInterior { f.size.width -= Self.glyphWidth }
        super.drawSortIndicator(withFrame: f, in: controlView, ascending: ascending, priority: priority)
    }
}

final class FilterHeaderView: NSTableHeaderView {
    var onFilterClick: ((Int) -> Void)?
    var onMenu: ((Int) -> NSMenu?)?

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let col = column(at: p)
        if col >= 0, let table = tableView,
           let cell = table.tableColumns[col].headerCell as? FilterHeaderCell, cell.filterable,
           FilterHeaderCell.glyphRect(in: headerRect(ofColumn: col)).insetBy(dx: -2, dy: 0).contains(p) {
            onFilterClick?(col)
            return
        }
        super.mouseDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        onMenu?(column(at: convert(event.locationInWindow, from: nil)))
    }
}

// MARK: - Table

final class FileTableView: NSTableView {
    weak var controller: ListViewController?

    override func keyDown(with event: NSEvent) {
        if controller?.handleKey(event) == true { return }
        super.keyDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        if row >= 0 && !selectedRowIndexes.contains(row) {
            selectRowIndexes([row], byExtendingSelection: false)
        } else if row < 0 {
            deselectAll(nil)
        }
        return controller?.host?.contextMenu()
    }
}

final class NameCellView: NSTableCellView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        let iv = NSImageView()
        iv.imageScaling = .scaleProportionallyUpOrDown
        iv.translatesAutoresizingMaskIntoConstraints = false
        let tf = NSTextField(labelWithString: "")
        tf.lineBreakMode = .byTruncatingMiddle
        tf.translatesAutoresizingMaskIntoConstraints = false
        tf.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(iv)
        addSubview(tf)
        imageView = iv
        textField = tf
        NSLayoutConstraint.activate([
            iv.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            iv.centerYAnchor.constraint(equalTo: centerYAnchor),
            iv.widthAnchor.constraint(equalToConstant: 16),
            iv.heightAnchor.constraint(equalToConstant: 16),
            tf.leadingAnchor.constraint(equalTo: iv.trailingAnchor, constant: 6),
            tf.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            tf.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}

final class TextCellView: NSTableCellView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        let tf = NSTextField(labelWithString: "")
        tf.lineBreakMode = .byTruncatingTail
        tf.textColor = .secondaryLabelColor
        tf.translatesAutoresizingMaskIntoConstraints = false
        tf.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(tf)
        textField = tf
        NSLayoutConstraint.activate([
            tf.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            tf.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            tf.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}

// MARK: - Controller

final class ListViewController: NSViewController, ContentPane, NSTableViewDataSource, NSTableViewDelegate {
    struct Column {
        let id: String
        let title: String
        let width: CGFloat
        let facet: FilterFacet?
        let sort: SortKey
        var hidden = false
        var rightAligned = false
    }

    static let columns: [Column] = [
        Column(id: "name", title: "Name", width: 320, facet: .name, sort: .name),
        Column(id: "folder", title: "Folder", width: 180, facet: nil, sort: .folder),
        Column(id: "modified", title: "Date Modified", width: 150, facet: .modified, sort: .modified),
        Column(id: "kind", title: "Type", width: 150, facet: .kind, sort: .kind),
        Column(id: "size", title: "Size", width: 90, facet: .size, sort: .size, rightAligned: true),
        Column(id: "ext", title: "Extension", width: 80, facet: .ext, sort: .ext),
        Column(id: "created", title: "Date Created", width: 150, facet: .created, sort: .created, hidden: true),
    ]

    weak var host: BrowserViewController?
    let tableView = FileTableView()
    let headerView = FilterHeaderView(frame: NSRect(x: 0, y: 0, width: 600, height: 28))
    private(set) var items: [FileItem] = []
    private var updatingSort = false

    var focusView: NSView { tableView }

    override func loadView() {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder

        tableView.controller = self
        tableView.style = .fullWidth
        tableView.rowSizeStyle = .custom
        tableView.rowHeight = 22
        tableView.intercellSpacing = NSSize(width: 6, height: 0)
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.allowsMultipleSelection = true
        tableView.allowsColumnReordering = true
        tableView.allowsColumnResizing = true
        tableView.columnAutoresizingStyle = .noColumnAutoresizing
        tableView.headerView = headerView
        headerView.onFilterClick = { [weak self] col in self?.openFilter(forColumn: col) }
        headerView.onMenu = { [weak self] col in self?.headerMenu(forColumn: col) }

        for c in Self.columns {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(c.id))
            let cell = FilterHeaderCell(textCell: c.title)
            cell.font = col.headerCell.font
            cell.alignment = c.rightAligned ? .right : .left
            cell.filterable = c.facet != nil
            col.headerCell = cell
            col.title = c.title
            col.width = c.width
            col.minWidth = 50
            col.isHidden = c.hidden
            col.sortDescriptorPrototype = NSSortDescriptor(key: c.sort.rawValue, ascending: true)
            if let facet = c.facet {
                col.headerToolTip = "Click to sort · click ▾ to filter by \(facet.title.lowercased())"
            }
            tableView.addTableColumn(col)
        }
        if !TestMode.isActive {
            tableView.autosaveName = "SiftDetailsColumns2"
            tableView.autosaveTableColumns = true
        }

        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(doubleClicked(_:))
        tableView.setDraggingSourceOperationMask([.copy, .move, .link, .generic], forLocal: false)
        tableView.setDraggingSourceOperationMask([.copy, .move, .generic], forLocal: true)
        tableView.registerForDraggedTypes([.fileURL])

        scroll.documentView = tableView
        view = scroll
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        fitNameColumn()
    }

    /// The Name column absorbs width changes (window, sidebar, preview pane), like Finder.
    /// Below 200 pt it stops shrinking and the table scrolls horizontally instead.
    func fitNameColumn() {
        guard let clip = (view as? NSScrollView)?.contentView, clip.bounds.width > 100,
              let name = tableView.tableColumn(withIdentifier: .init("name")) else { return }
        let total = tableView.tableColumns.filter { !$0.isHidden }
            .reduce(0) { $0 + $1.width + tableView.intercellSpacing.width }
        let delta = clip.bounds.width - total
        guard abs(delta) > 1 else { return }
        let width = max(200, name.width + delta)
        if abs(width - name.width) > 0.5 { name.width = width }
    }

    // MARK: ContentPane

    var selectedItems: [FileItem] {
        tableView.selectedRowIndexes.compactMap { $0 < items.count ? items[$0] : nil }
    }

    var focusedItem: FileItem? {
        let row = tableView.selectedRow
        return row >= 0 && row < items.count ? items[row] : nil
    }

    func setItems(_ newItems: [FileItem], selecting: Set<URL>?, reveal: URL?) {
        let keep = selecting ?? Set(selectedItems.map(\.url))
        items = newItems
        tableView.reloadData()
        var rows = IndexSet()
        if !keep.isEmpty {
            for (i, item) in items.enumerated() where keep.contains(item.url) { rows.insert(i) }
        }
        tableView.selectRowIndexes(rows, byExtendingSelection: false)
        if let reveal, let row = items.firstIndex(where: { $0.url == reveal }) {
            tableView.scrollRowToVisible(row)
        }
    }

    func select(urls: [URL], reveal: Bool) {
        let set = Set(urls)
        var rows = IndexSet()
        for (i, item) in items.enumerated() where set.contains(item.url) { rows.insert(i) }
        tableView.selectRowIndexes(rows, byExtendingSelection: false)
        if reveal, let first = rows.first { tableView.scrollRowToVisible(first) }
    }

    func scrollToTop() {
        tableView.scroll(.zero)
    }

    /// Keys forwarded from the Quick Look panel. ←/→ act as previous/next, like a photo viewer.
    func forwardKey(_ event: NSEvent) {
        let rows = max(1, Int((tableView.enclosingScrollView?.contentView.bounds.height ?? 400) / tableView.rowHeight) - 1)
        let move: GridMove
        switch event.keyCode {
        case 123, 126: move = .up
        case 124, 125: move = .down
        case 115: move = .home
        case 119: move = .end
        case 116: move = .pageUp(rows: rows)
        case 121: move = .pageDown(rows: rows)
        default: return
        }
        let current = tableView.selectedRow >= 0 ? tableView.selectedRow : nil
        guard let target = GridNavigator.target(from: current, move: move, count: items.count, columns: 1) else { return }
        tableView.selectRowIndexes(IndexSet(integer: target), byExtendingSelection: false)
        tableView.scrollRowToVisible(target)
    }

    func screenRect(for url: URL) -> NSRect? {
        guard let row = items.firstIndex(where: { $0.url == url }),
              let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? NSTableCellView,
              let iv = cell.imageView, let window = iv.window else { return nil }
        return window.convertToScreen(iv.convert(iv.bounds, to: nil))
    }

    // MARK: Columns

    func setFolderColumnVisible(_ visible: Bool) {
        tableView.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("folder"))?.isHidden = !visible
        fitNameColumn()
    }

    func setSort(_ spec: SortSpec) {
        updatingSort = true
        tableView.sortDescriptors = [NSSortDescriptor(key: spec.key.rawValue, ascending: spec.ascending)]
        updatingSort = false
    }

    func updateFilterIndicators(_ filter: FilterState) {
        for col in tableView.tableColumns {
            guard let cell = col.headerCell as? FilterHeaderCell,
                  let def = Self.columns.first(where: { $0.id == col.identifier.rawValue }) else { continue }
            cell.filterActive = def.facet.map(filter.isActive) ?? false
        }
        headerView.needsDisplay = true
    }

    private func openFilter(forColumn index: Int) {
        let col = tableView.tableColumns[index]
        guard let facet = Self.columns.first(where: { $0.id == col.identifier.rawValue })?.facet else { return }
        host?.presentFilter(facet, single: true, relativeTo: headerView.headerRect(ofColumn: index), of: headerView)
    }

    private func headerMenu(forColumn index: Int) -> NSMenu {
        let menu = NSMenu()
        if index >= 0, let def = Self.columns.first(where: { $0.id == tableView.tableColumns[index].identifier.rawValue }),
           def.facet != nil {
            let item = NSMenuItem(title: "Filter by \(def.title)…", action: #selector(menuOpenFilter(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            menu.addItem(item)
            menu.addItem(.separator())
        }
        for col in tableView.tableColumns where col.identifier.rawValue != "name" {
            let item = NSMenuItem(title: col.title, action: #selector(toggleColumn(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = col
            item.state = col.isHidden ? .off : .on
            menu.addItem(item)
        }
        return menu
    }

    @objc private func menuOpenFilter(_ sender: NSMenuItem) {
        openFilter(forColumn: sender.tag)
    }

    @objc private func toggleColumn(_ sender: NSMenuItem) {
        guard let col = sender.representedObject as? NSTableColumn else { return }
        col.isHidden.toggle()
        fitNameColumn()
    }

    // MARK: Keys & actions

    func handleKey(_ event: NSEvent) -> Bool {
        // Home/End select the first/last item (Explorer) instead of only scrolling.
        if (event.keyCode == 115 || event.keyCode == 119), cleanModifiers(event).subtracting(.shift).isEmpty, !items.isEmpty {
            let target = event.keyCode == 115 ? 0 : items.count - 1
            if cleanModifiers(event).contains(.shift), tableView.selectedRow >= 0 {
                let anchor = tableView.selectedRow
                tableView.selectRowIndexes(IndexSet(integersIn: min(anchor, target)...max(anchor, target)),
                                           byExtendingSelection: false)
            } else {
                tableView.selectRowIndexes(IndexSet(integer: target), byExtendingSelection: false)
            }
            tableView.scrollRowToVisible(target)
            return true
        }
        let action = commonKeyAction(event)
        guard action != .none, let host else { return false }
        return host.perform(action)
    }

    @objc private func doubleClicked(_ sender: Any?) {
        guard tableView.clickedRow >= 0 else { return }
        host?.openSelection(nil)
    }

    // MARK: Data source / delegate

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let tableColumn, row < items.count else { return nil }
        let item = items[row]
        let id = tableColumn.identifier
        if id.rawValue == "name" {
            let cell = tableView.makeView(withIdentifier: id, owner: nil) as? NameCellView
                ?? { let c = NameCellView(); c.identifier = id; return c }()
            cell.textField?.stringValue = item.name
            cell.imageView?.image = IconProvider.icon(for: item)
            cell.alphaValue = item.isHidden ? 0.55 : 1
            return cell
        }
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? TextCellView
            ?? { let c = TextCellView(); c.identifier = id; return c }()
        let text: String
        switch id.rawValue {
        case "modified": text = Format.date(item.modified)
        case "created": text = Format.date(item.created)
        case "kind": text = item.typeDescription
        case "size": text = Format.size(item.size)
        case "ext": text = item.ext
        case "folder": text = item.relativeDir.isEmpty ? "." : item.relativeDir
        default: text = ""
        }
        cell.textField?.stringValue = text
        cell.textField?.alignment = id.rawValue == "size" ? .right : .left
        cell.alphaValue = item.isHidden ? 0.55 : 1
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        host?.selectionChanged()
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard !updatingSort, let d = tableView.sortDescriptors.first, let key = d.key,
              let sortKey = SortKey(rawValue: key) else { return }
        host?.setSort(key: sortKey, ascending: d.ascending)
    }

    func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
        tableColumn?.identifier.rawValue == "name" ? items[row].name : nil
    }

    // Drag out
    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        items[row].url as NSURL
    }

    // Drop in (onto a folder row, or anywhere else = current folder)
    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        guard let host else { return [] }
        if dropOperation == .on, row < items.count, items[row].isDirectory {
            return host.dropOperation(for: info, into: items[row].url)
        }
        tableView.setDropRow(-1, dropOperation: .on)
        return host.dropOperation(for: info, into: host.model.location)
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        guard let host else { return false }
        let target = (row >= 0 && row < items.count && items[row].isDirectory) ? items[row].url : host.model.location
        return host.performDrop(info, into: target)
    }
}
