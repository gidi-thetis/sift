import AppKit
import SiftCore

/// Favorites, pinned folders ("Quick access") and mounted volumes.
final class SidebarViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    enum Section { case favorites, pinned, volumes, trash }

    enum Row {
        case header(String)
        case place(title: String, url: URL, symbol: String, section: Section)
    }

    weak var host: BrowserViewController?
    let tableView = NSTableView()
    private(set) var rows: [Row] = []
    private var syncingSelection = false

    var currentURL: URL? {
        didSet { syncSelection() }
    }

    override func loadView() {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false

        let col = NSTableColumn(identifier: .init("place"))
        tableView.addTableColumn(col)
        tableView.headerView = nil
        tableView.style = .sourceList
        tableView.rowSizeStyle = .default
        tableView.floatsGroupRows = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.backgroundColor = .clear
        tableView.menu = NSMenu()
        tableView.menu?.delegate = self
        tableView.registerForDraggedTypes([.fileURL])
        scroll.documentView = tableView
        view = scroll

        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(self, selector: #selector(reload), name: NSWorkspace.didMountNotification, object: nil)
        ws.addObserver(self, selector: #selector(reload), name: NSWorkspace.didUnmountNotification, object: nil)
        ws.addObserver(self, selector: #selector(reload), name: NSWorkspace.didRenameVolumeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: .pinnedFoldersChanged, object: nil)
        reload()
    }

    deinit {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
    }

    @objc func reload() {
        let fm = FileManager.default
        func dir(_ d: FileManager.SearchPathDirectory) -> URL? { fm.urls(for: d, in: .userDomainMask).first }
        var r: [Row] = [.header("Favorites")]
        let favorites: [(String, URL?, String)] = [
            ("Home", fm.homeDirectoryForCurrentUser, "house"),
            ("Desktop", dir(.desktopDirectory), "menubar.dock.rectangle"),
            ("Documents", dir(.documentDirectory), "doc"),
            ("Downloads", dir(.downloadsDirectory), "arrow.down.circle"),
            ("Pictures", dir(.picturesDirectory), "photo"),
            ("Movies", dir(.moviesDirectory), "film"),
            ("Music", dir(.musicDirectory), "music.note"),
            ("Applications", URL(fileURLWithPath: "/Applications"), "square.grid.3x3"),
        ]
        for (title, url, symbol) in favorites {
            if let url, fm.fileExists(atPath: url.path) {
                r.append(.place(title: title, url: url, symbol: symbol, section: .favorites))
            }
        }
        let icloud = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
        if fm.fileExists(atPath: icloud.path) {
            r.append(.place(title: "iCloud Drive", url: icloud, symbol: "icloud", section: .favorites))
        }
        r.append(.place(title: "Trash", url: Places.trash, symbol: "trash", section: .trash))

        let pinned = Prefs.pinned
        if !pinned.isEmpty {
            r.append(.header("Pinned"))
            for url in pinned {
                r.append(.place(title: fm.displayName(atPath: url.path), url: url, symbol: "pin", section: .pinned))
            }
        }

        r.append(.header("Locations"))
        let keys: [URLResourceKey] = [.volumeLocalizedNameKey, .volumeIsInternalKey, .volumeIsEjectableKey,
                                      .volumeIsLocalKey, .volumeIsBrowsableKey]
        for url in fm.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? [] {
            let v = try? url.resourceValues(forKeys: Set(keys))
            guard v?.volumeIsBrowsable ?? true else { continue }
            let name = v?.volumeLocalizedName ?? url.lastPathComponent
            let symbol = !(v?.volumeIsLocal ?? true) ? "network"
                : (v?.volumeIsEjectable ?? false) || !(v?.volumeIsInternal ?? true) ? "externaldrive" : "internaldrive"
            r.append(.place(title: name, url: url, symbol: symbol, section: .volumes))
        }
        rows = r
        tableView.reloadData()
        syncSelection()
    }

    private func syncSelection() {
        guard let current = currentURL?.standardizedFileURL else { return }
        syncingSelection = true
        defer { syncingSelection = false }
        if let i = rows.firstIndex(where: {
            if case let .place(_, url, _, _) = $0 { return url.standardizedFileURL == current }
            return false
        }) {
            tableView.selectRowIndexes([i], byExtendingSelection: false)
        } else {
            tableView.deselectAll(nil)
        }
    }

    func place(at row: Int) -> (url: URL, section: Section)? {
        guard row >= 0, row < rows.count, case let .place(_, url, _, section) = rows[row] else { return nil }
        return (url, section)
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        if case .header = rows[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        place(at: row) != nil
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case let .header(title):
            let tf = NSTextField(labelWithString: title)
            tf.font = .systemFont(ofSize: 11, weight: .semibold)
            tf.textColor = .secondaryLabelColor
            let cell = NSTableCellView()
            cell.addSubview(tf)
            tf.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                tf.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                tf.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
            return cell
        case let .place(title, url, symbol, _):
            let id = NSUserInterfaceItemIdentifier("PlaceCell")
            let cell = tableView.makeView(withIdentifier: id, owner: nil) as? NSTableCellView ?? {
                let c = NSTableCellView()
                c.identifier = id
                let iv = NSImageView()
                let tf = NSTextField(labelWithString: "")
                tf.lineBreakMode = .byTruncatingTail
                for v in [iv, tf] as [NSView] {
                    v.translatesAutoresizingMaskIntoConstraints = false
                    c.addSubview(v)
                }
                c.imageView = iv
                c.textField = tf
                NSLayoutConstraint.activate([
                    iv.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 2),
                    iv.centerYAnchor.constraint(equalTo: c.centerYAnchor),
                    iv.widthAnchor.constraint(equalToConstant: 18),
                    tf.leadingAnchor.constraint(equalTo: iv.trailingAnchor, constant: 6),
                    tf.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -2),
                    tf.centerYAnchor.constraint(equalTo: c.centerYAnchor),
                ])
                return c
            }()
            cell.textField?.stringValue = title
            cell.imageView?.image = NSImage.symbol(symbol, title)
            cell.imageView?.contentTintColor = .controlAccentColor
            cell.toolTip = url.path
            return cell
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !syncingSelection, let p = place(at: tableView.selectedRow) else { return }
        host?.navigate(to: p.url)
    }

    // Drop files onto a sidebar folder to copy/move them there.
    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        guard dropOperation == .on, let p = place(at: row), let host else { return [] }
        if p.section == .trash {
            // Like the Trash in the Dock: whatever is dropped is moved to the Trash.
            let mask = info.draggingSourceOperationMask
            guard !FileOps.fileURLs(from: info.draggingPasteboard).isEmpty else { return [] }
            if !mask.intersection([.move, .generic]).isEmpty { return .move }
            return mask.contains(.delete) ? .delete : []
        }
        return host.dropOperation(for: info, into: p.url)
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        guard let p = place(at: row), let host else { return false }
        if p.section == .trash { return host.trashDropped(FileOps.fileURLs(from: info.draggingPasteboard)) }
        return host.performDrop(info, into: p.url)
    }
}

extension SidebarViewController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        fill(menu, forRow: tableView.clickedRow)
    }

    /// The right-click menu for one sidebar row.
    func fill(_ menu: NSMenu, forRow row: Int) {
        guard let p = place(at: row) else { return }
        menu.add("Open in New Tab", #selector(openInNewTab(_:)), target: self, represented: p.url)
        if p.section == .trash {
            menu.add("Open in Finder", #selector(openTrashInFinder(_:)), target: self)
            return
        }
        menu.add("Show in Finder", #selector(showInFinder(_:)), target: self, represented: p.url)
        if p.section == .pinned {
            menu.separator()
            menu.add("Remove from Sidebar", #selector(unpin(_:)), target: self, represented: p.url)
        }
        if p.section == .volumes, p.url.path != "/" {
            menu.separator()
            menu.add("Eject", #selector(eject(_:)), target: self, represented: p.url)
        }
    }

    @objc private func openInNewTab(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        host?.openInNewTab(url)
    }

    @objc private func openTrashInFinder(_ sender: NSMenuItem) {
        Places.openTrashInFinder()
    }

    @objc private func showInFinder(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    @objc private func unpin(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        Prefs.pinned = Prefs.pinned.filter { $0.standardizedFileURL != url.standardizedFileURL }
    }

    @objc private func eject(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        do {
            try NSWorkspace.shared.unmountAndEjectDevice(at: url)
        } catch {
            FileOps.present(error, in: view.window)
        }
    }
}
