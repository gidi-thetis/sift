import AppKit
import Combine
import Quartz
import SiftCore
import SwiftUI

/// Hosts the active pane plus an overlay for empty/error states.
final class ContentContainerViewController: NSViewController {
    private let message = NSTextField(wrappingLabelWithString: "")
    private let actions = [ClosureButton(title: "", handler: {}), ClosureButton(title: "", handler: {})]
    private lazy var overlay: NSStackView = {
        let buttons = NSStackView(views: actions)
        buttons.spacing = 8
        let s = NSStackView(views: [message, buttons])
        s.orientation = .vertical
        s.spacing = 10
        s.translatesAutoresizingMaskIntoConstraints = false
        return s
    }()
    private var current: NSView?

    override func loadView() {
        view = NSView()
        message.alignment = .center
        message.textColor = .secondaryLabelColor
        message.font = .systemFont(ofSize: 13)
        view.addSubview(overlay)
        NSLayoutConstraint.activate([
            overlay.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            overlay.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            overlay.widthAnchor.constraint(lessThanOrEqualToConstant: 380),
        ])
        overlay.isHidden = true
    }

    func show(_ pane: NSView) {
        guard pane !== current else { return }
        current?.removeFromSuperview()
        pane.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(pane, positioned: .below, relativeTo: overlay)
        NSLayoutConstraint.activate([
            pane.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            pane.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            pane.topAnchor.constraint(equalTo: view.topAnchor),
            pane.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        current = pane
    }

    func setMessage(_ text: String?, buttons: [(String, () -> Void)] = []) {
        overlay.isHidden = text == nil
        message.stringValue = text ?? ""
        for (i, button) in actions.enumerated() {
            let spec = i < buttons.count ? buttons[i] : nil
            button.isHidden = spec == nil
            button.title = spec?.0 ?? ""
            button.handler = spec?.1
        }
    }

    /// What the overlay shows (for tests): the message and the visible buttons.
    var shownMessage: String? { overlay.isHidden ? nil : message.stringValue }
    var shownButtons: [ClosureButton] { overlay.isHidden ? [] : actions.filter { !$0.isHidden } }
}

// MARK: -

final class BrowserViewController: NSViewController, NSMenuItemValidation, NSSearchFieldDelegate,
    QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    let model: BrowserModel
    private(set) var viewMode: ViewMode = Prefs.viewMode

    private(set) lazy var navBar = NavigationBar(target: self)
    private(set) lazy var filterBar = FilterBar(target: self)
    let statusBar = StatusBar()
    private let splitVC = NSSplitViewController()
    let sidebarVC = SidebarViewController()
    let contentVC = ContentContainerViewController()
    let previewVC = PreviewPaneViewController()
    let listVC = ListViewController()
    let gridVC = GridViewController()
    private var sidebarItem: NSSplitViewItem!
    private var previewItem: NSSplitViewItem!
    private(set) var filterPopover: NSPopover?
    private var quickLookItems: [FileItem] = []
    private var quickLookKeyMonitor: Any?
    private var promptDelegate: PromptFieldDelegate?
    /// The last text the filter box sent. Filter updates arrive a moment later; by then the box may
    /// hold newer typing, so a pattern that came from the box is never written back into it.
    private var patternFromSearchField: String?
    private var cancellables = Set<AnyCancellable>()

    var onLocationChange: ((URL) -> Void)?

    var activePane: ContentPane { viewMode == .list ? listVC : gridVC }

    init(location: URL) {
        let filter = FilterState()
        filter.showHidden = Prefs.showHidden
        filter.foldersAlwaysVisible = Prefs.foldersAlwaysVisible
        filter.patternMode = Prefs.patternMode
        model = BrowserModel(location: location, filter: filter, sort: Prefs.sort)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: Layout

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 1180, height: 740))
        view = root

        listVC.host = self
        gridVC.host = self
        sidebarVC.host = self
        gridVC.iconSize = CGFloat(Prefs.iconSize)
        contentVC.addChild(listVC)
        contentVC.addChild(gridVC)

        sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebarVC)
        sidebarItem.minimumThickness = 150
        sidebarItem.maximumThickness = 340
        let contentItem = NSSplitViewItem(viewController: contentVC)
        contentItem.minimumThickness = 320
        contentItem.holdingPriority = .init(240)
        previewItem = NSSplitViewItem(viewController: previewVC)
        previewItem.canCollapse = true
        previewItem.minimumThickness = 220
        previewItem.maximumThickness = 900
        previewItem.holdingPriority = .init(255)
        previewItem.isCollapsed = !Prefs.previewVisible
        previewVC.isActive = Prefs.previewVisible
        splitVC.splitViewItems = [sidebarItem, contentItem, previewItem]
        if !TestMode.isActive { splitVC.splitView.autosaveName = "SiftMainSplit" }
        addChild(splitVC)

        let separator1 = NSBox()
        separator1.boxType = .separator
        let separator2 = NSBox()
        separator2.boxType = .separator
        let separator3 = NSBox()
        separator3.boxType = .separator
        let views: [NSView] = [navBar, separator1, filterBar, separator2, splitVC.view, separator3, statusBar]
        for v in views {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
            NSLayoutConstraint.activate([
                v.leadingAnchor.constraint(equalTo: root.leadingAnchor),
                v.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            ])
        }
        NSLayoutConstraint.activate([
            navBar.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor),
            separator1.topAnchor.constraint(equalTo: navBar.bottomAnchor),
            filterBar.topAnchor.constraint(equalTo: separator1.bottomAnchor),
            separator2.topAnchor.constraint(equalTo: filterBar.bottomAnchor),
            splitVC.view.topAnchor.constraint(equalTo: separator2.bottomAnchor),
            separator3.topAnchor.constraint(equalTo: splitVC.view.bottomAnchor),
            statusBar.topAnchor.constraint(equalTo: separator3.bottomAnchor),
            statusBar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])

        navBar.address.onComponentClick = { [weak self] url in self?.navigate(to: url) }
        navBar.address.onNavigate = { [weak self] text in self?.navigate(toTypedPath: text) }
        contentVC.show(activePane.view)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        model.onItemsChanged = { [weak self] hint in self?.itemsChanged(hint) }
        model.onLocationChanged = { [weak self] in self?.locationChanged() }
        model.onLoadingChanged = { [weak self] in self?.updateStatus() }
        model.filter.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.filtersChanged() }
            .store(in: &cancellables)
        listVC.setSort(model.sort)
        filtersChanged()
        model.start()
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        locationChanged()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(activePane.focusView)
    }

    // MARK: Model callbacks

    private func itemsChanged(_ hint: [URL]?) {
        let selecting = hint.map(Set.init)
        activePane.setItems(model.visibleItems, selecting: selecting, reveal: hint?.first)
        if let hint, hint.isEmpty { activePane.scrollToTop() }
        updateEmptyState()
        updateStatus()
        updateFilterBar()
        selectionChanged()
    }

    private func locationChanged() {
        let url = model.location
        navBar.address.url = url
        navBar.back.isEnabled = model.canGoBack
        navBar.forward.isEnabled = model.canGoForward
        navBar.up.isEnabled = model.canGoUp
        sidebarVC.currentURL = url
        listVC.setFolderColumnVisible(model.recursive)
        filterBar.subfoldersButton.state = model.recursive ? .on : .off
        view.window?.title = FileManager.default.displayName(atPath: url.path)
        view.window?.representedURL = url
        Prefs.lastLocation = url
        onLocationChange?(url)
    }

    private func filtersChanged() {
        let f = model.filter
        if navBar.search.stringValue != f.pattern && f.pattern != patternFromSearchField {
            navBar.search.stringValue = f.pattern
        }
        navBar.modeControl.selectedSegment = PatternMode.allCases.firstIndex(of: f.patternMode) ?? 0
        navBar.caseButton.state = f.caseSensitive ? .on : .off
        let error = f.nameMatcher.error
        navBar.search.textColor = error == nil ? .labelColor : .systemRed
        navBar.search.toolTip = error ?? "Filter this folder by name (⌘F)"
        listVC.updateFilterIndicators(f)
        Prefs.showHidden = f.showHidden
        Prefs.foldersAlwaysVisible = f.foldersAlwaysVisible
        Prefs.patternMode = f.patternMode
        updateFilterBar()
        updateStatus()
    }

    func selectionChanged() {
        let selected = activePane.selectedItems
        previewVC.show(selected, model: model)
        updateStatus()
        if QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(),
           panel.isVisible, panel.dataSource === self, !selected.isEmpty {
            quickLookItems = selected
            panel.reloadData()
        }
    }

    // MARK: Bars

    private func updateFilterBar() {
        let f = model.filter
        let bar = filterBar
        bar.chips.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for facet in f.activeFacets {
            guard let text = f.summary(facet) else { continue }
            let chip = ChipView(title: text, tooltip: "Edit the \(facet.title.lowercased()) filter")
            chip.onOpen = { [weak self, weak chip] in
                guard let self, let chip else { return }
                self.presentFilter(facet, single: true, relativeTo: chip.bounds, of: chip)
            }
            chip.onClear = { [weak self] in self?.model.filter.clear(facet) }
            bar.chips.addArrangedSubview(chip)
        }
        if model.recursive {
            let chip = ChipView(title: "Including subfolders", tooltip: "Showing everything below this folder")
            chip.onClear = { [weak self] in self?.model.setRecursive(false) }
            bar.chips.addArrangedSubview(chip)
        }
        let active = f.hasActiveFilters
        bar.clearButton.isHidden = !active
        bar.filtersButton.contentTintColor = active ? .controlAccentColor : nil
        bar.filtersButton.image = NSImage.symbol(active ? "line.3.horizontal.decrease.circle.fill"
                                                        : "line.3.horizontal.decrease.circle", "Filters", size: 13)
        bar.viewMode.selectedSegment = viewMode == .grid ? 0 : 1
        bar.sizeSlider.isHidden = viewMode != .grid
        bar.sizeSlider.doubleValue = Double(gridVC.iconSize)
        bar.previewButton.state = previewItem.isCollapsed ? .off : .on
        bar.subfoldersButton.state = model.recursive ? .on : .off
        rebuildOptionsMenu()
    }

    private func rebuildOptionsMenu() {
        let menu = NSMenu()
        menu.add("", nil).image = NSImage.symbol("slider.horizontal.3", "Options", size: 13)
        menu.add("Show Hidden Files", #selector(toggleHidden(_:)), target: self).state = model.filter.showHidden ? .on : .off
        menu.add("Always Show Folders", #selector(toggleFoldersVisible(_:)), target: self).state =
            model.filter.foldersAlwaysVisible ? .on : .off
        menu.add("Keep Filters When Changing Folder", #selector(toggleKeepFilters(_:)), target: self).state =
            model.keepFiltersOnNavigate ? .on : .off
        menu.separator()
        let sort = NSMenuItem(title: "Sort By", action: nil, keyEquivalent: "")
        sort.submenu = sortMenu()
        menu.addItem(sort)
        filterBar.options.menu = menu
    }

    func sortMenu() -> NSMenu {
        let menu = NSMenu()
        for key in SortKey.allCases where key != .folder || model.recursive {
            menu.add(key.title, #selector(sortBy(_:)), target: self, represented: key.rawValue).state =
                model.sort.key == key ? .on : .off
        }
        menu.separator()
        menu.add("Ascending", #selector(sortAscending(_:)), target: self).state = model.sort.ascending ? .on : .off
        menu.add("Descending", #selector(sortDescending(_:)), target: self).state = model.sort.ascending ? .off : .on
        menu.separator()
        menu.add("Folders First", #selector(toggleFoldersFirst(_:)), target: self).state =
            model.sort.foldersFirst ? .on : .off
        return menu
    }

    func updateStatus() {
        let total = model.allItems.filter { model.filter.showHidden || !$0.isHidden }.count
        let shown = model.visibleItems.count
        var text = Format.items(shown)
        if shown != total { text += " shown of \(Format.count(total))" }
        let selected = activePane.selectedItems
        if !selected.isEmpty {
            let bytes = selected.compactMap(\.size).reduce(0, +)
            text += "   ·   \(Format.count(selected.count)) selected"
            if bytes > 0 { text += " (\(Format.size(bytes)))" }
        }
        if let error = model.filter.nameMatcher.error { text += "   ·   ⚠︎ \(error)" }
        statusBar.left.stringValue = text
        filterBar.countLabel.stringValue = model.filter.hasActiveFilters ? "\(Format.count(shown)) of \(Format.count(total))" : ""

        if model.isLoading {
            statusBar.spinner.startAnimation(nil)
            statusBar.right.stringValue = model.recursive ? "Scanning… \(Format.count(model.allItems.count)) items" : "Loading…"
        } else {
            statusBar.spinner.stopAnimation(nil)
            statusBar.right.stringValue = model.truncated
                ? "Stopped after \(Format.count(BrowserModel.recursiveLimit)) items" : ""
        }
    }

    private func updateEmptyState() {
        let inTrash = Places.isTrash(model.location)
        if model.loadError != nil && inTrash && model.loadErrorIsPermission {
            contentVC.setMessage("macOS only lets apps show the Trash with Full Disk Access. To see it here, turn on Sift "
                + "in System Settings → Privacy & Security → Full Disk Access, then quit and reopen Sift.",
                buttons: [("Open in Finder", { Places.openTrashInFinder() }),
                          ("Open Privacy Settings", { Places.openFullDiskAccessSettings() })])
        } else if let error = model.loadError {
            contentVC.setMessage(error, buttons: [("Go to Enclosing Folder", { [weak self] in self?.model.goUp() })])
        } else if model.visibleItems.isEmpty && !model.isLoading {
            if model.filter.hasActiveFilters {
                contentVC.setMessage("No items match the current filters.",
                                     buttons: [("Clear Filters", { [weak self] in self?.model.filter.clearAll() })])
            } else if !model.allItems.isEmpty && !model.filter.showHidden {
                contentVC.setMessage(inTrash ? "The Trash is empty." : "This folder only contains hidden items.",
                                     buttons: inTrash ? [] : [("Show Hidden Files", { [weak self] in
                                         self?.model.filter.showHidden = true
                                     })])
            } else {
                contentVC.setMessage(inTrash ? "The Trash is empty." : "This folder is empty.")
            }
        } else {
            contentVC.setMessage(nil)
        }
    }

    // MARK: Navigation

    func navigate(to url: URL, selecting: [URL] = []) {
        model.navigate(to: url, selecting: selecting)
        view.window?.makeFirstResponder(activePane.focusView)
    }

    private func navigate(toTypedPath text: String) {
        defer { view.window?.makeFirstResponder(activePane.focusView) }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var path = (trimmed as NSString).expandingTildeInPath
        if !path.hasPrefix("/") { path = model.location.appendingPathComponent(path).path }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            NSSound.beep()
            statusBar.left.stringValue = "No such folder: \(url.path)"
            return
        }
        if isDir.boolValue && !NSWorkspace.shared.isFilePackage(atPath: url.path) {
            model.navigate(to: url)
        } else {
            model.navigate(to: url.deletingLastPathComponent(), selecting: [url])
        }
    }

    func openInNewTab(_ url: URL) {
        AppDelegate.shared.openTab(at: url, from: view.window)
    }

    // MARK: Opening

    @objc func openSelection(_ sender: Any?) {
        let items = activePane.selectedItems
        guard !items.isEmpty else { return }
        if items.count == 1, let item = items.first, let folder = folderTarget(of: item) {
            navigate(to: folder)
            return
        }
        for item in items {
            if let folder = folderTarget(of: item) {
                openInNewTab(folder)
            } else {
                NSWorkspace.shared.open(item.url)
            }
        }
    }

    /// The folder to navigate into for folders, folder symlinks and folder aliases; nil for files.
    private func folderTarget(of item: FileItem) -> URL? {
        if item.isDirectory { return item.url }
        if item.isAlias, let resolved = try? URL(resolvingAliasFileAt: item.url),
           (try? resolved.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
           !NSWorkspace.shared.isFilePackage(atPath: resolved.path) {
            return resolved
        }
        return nil
    }

    @objc func openWithApp(_ sender: NSMenuItem) {
        guard let app = sender.representedObject as? URL else { return }
        let urls = activePane.selectedItems.map(\.url)
        NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }

    @objc func showPackageContents(_ sender: Any?) {
        guard let item = activePane.selectedItems.first, item.isPackage else { return }
        navigate(to: item.url)
    }

    func perform(_ action: KeyAction) -> Bool {
        switch action {
        case .open: openSelection(nil)
        case .quickLook: toggleQuickLook(nil)
        case .goUp: model.goUp()
        case .trash: moveToTrash(nil)
        case .rename: renameSelection(nil)
        case .back: model.goBack()
        case .forward: model.goForward()
        case .refresh: model.reload()
        case .escape:
            guard !activePane.selectedItems.isEmpty else { return false }
            activePane.select(urls: [], reveal: false)
            selectionChanged()
        case .none: return false
        }
        return true
    }

    // MARK: Filters UI

    /// Opens the filter popover for one facet (column header / chip) or all facets (Filters button).
    func presentFilter(_ facet: FilterFacet, single: Bool, relativeTo rect: NSRect, of positioningView: NSView) {
        filterPopover?.close()
        let facets = single ? [facet] : FilterFacet.allCases
        let host = NSHostingController(rootView: FilterPanelView(filter: model.filter, model: model,
                                                                 facets: facets, initial: facet))
        host.sizingOptions = [.preferredContentSize]
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.contentViewController = host
        popover.show(relativeTo: rect, of: positioningView, preferredEdge: .maxY)
        filterPopover = popover
    }

    var isShowingFilterPopover: Bool { filterPopover?.isShown ?? false }

    @objc func showFilters(_ sender: Any?) {
        let first = model.filter.activeFacets.first ?? .ext
        presentFilter(first, single: false, relativeTo: filterBar.filtersButton.bounds, of: filterBar.filtersButton)
    }

    @objc func clearAllFilters(_ sender: Any?) {
        model.filter.clearAll()
        if model.recursive { model.setRecursive(false) }
    }

    @objc func searchChanged(_ sender: NSSearchField) {
        patternFromSearchField = sender.stringValue
        model.filter.pattern = sender.stringValue
    }

    @objc func patternModeChanged(_ sender: NSSegmentedControl) {
        let modes = PatternMode.allCases
        if sender.selectedSegment >= 0 && sender.selectedSegment < modes.count {
            model.filter.patternMode = modes[sender.selectedSegment]
        }
    }

    @objc func caseSensitivityChanged(_ sender: NSButton) {
        model.filter.caseSensitive = sender.state == .on
    }

    @objc func focusSearch(_ sender: Any?) {
        view.window?.makeFirstResponder(navBar.search)
    }

    @objc func editAddress(_ sender: Any?) {
        navBar.address.beginEditing()
    }

    @objc func showOnlyExtension(_ sender: NSMenuItem) {
        guard let ext = sender.representedObject as? String else { return }
        model.filter.excludeExtensions = false
        model.filter.extensions = [ext]
    }

    @objc func hideExtension(_ sender: NSMenuItem) {
        guard let ext = sender.representedObject as? String else { return }
        if !model.filter.excludeExtensions {
            model.filter.extensions = []
            model.filter.excludeExtensions = true
        }
        model.filter.extensions.insert(ext)
    }

    @objc func showOnlyKind(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let kind = FileKind(rawValue: raw) else { return }
        model.filter.kinds = [kind]
    }

    // Search field: ↓ or Return moves into the file list, Esc on an empty field too.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard control === navBar.search else { return false }
        if selector == #selector(NSResponder.moveDown(_:)) || selector == #selector(NSResponder.insertNewline(_:)) {
            focusContentSelectingFirst()
            return true
        }
        if selector == #selector(NSResponder.cancelOperation(_:)) && navBar.search.stringValue.isEmpty {
            view.window?.makeFirstResponder(activePane.focusView)
            return true
        }
        return false
    }

    private func focusContentSelectingFirst() {
        view.window?.makeFirstResponder(activePane.focusView)
        if activePane.selectedItems.isEmpty, let first = model.visibleItems.first {
            activePane.select(urls: [first.url], reveal: true)
            selectionChanged()
        }
    }

    // MARK: View options

    func setViewMode(_ mode: ViewMode) {
        guard mode != viewMode else { return }
        let selection = Set(activePane.selectedItems.map(\.url))
        let focus = activePane.focusedItem?.url
        let hadFocus = view.window?.firstResponder === activePane.focusView
        viewMode = mode
        Prefs.viewMode = mode
        contentVC.show(activePane.view)
        activePane.setItems(model.visibleItems, selecting: selection, reveal: focus ?? selection.first)
        if hadFocus || view.window?.firstResponder === view.window {
            view.window?.makeFirstResponder(activePane.focusView)
        }
        updateFilterBar()
        selectionChanged()
    }

    func setSort(key: SortKey, ascending: Bool) {
        var spec = model.sort
        spec.key = key
        spec.ascending = ascending
        model.sort = spec
        Prefs.sort = spec
        listVC.setSort(spec)
        rebuildOptionsMenu()
    }

    @objc func viewModeChanged(_ sender: NSSegmentedControl) {
        setViewMode(sender.selectedSegment == 0 ? .grid : .list)
    }

    @objc func showAsGrid(_ sender: Any?) { setViewMode(.grid) }
    @objc func showAsList(_ sender: Any?) { setViewMode(.list) }

    @objc func iconSizeChanged(_ sender: NSSlider) {
        setIconSize(CGFloat(sender.doubleValue))
    }

    private func setIconSize(_ size: CGFloat) {
        let clamped = min(320, max(32, size.rounded()))
        gridVC.iconSize = clamped
        Prefs.iconSize = Double(clamped)
        filterBar.sizeSlider.doubleValue = Double(clamped)
    }

    @objc func biggerIcons(_ sender: Any?) {
        if viewMode != .grid { setViewMode(.grid) }
        setIconSize(gridVC.iconSize * 1.25)
    }

    @objc func smallerIcons(_ sender: Any?) {
        setIconSize(gridVC.iconSize / 1.25)
    }

    @objc func sortBy(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let key = SortKey(rawValue: raw) else { return }
        setSort(key: key, ascending: key == model.sort.key ? model.sort.ascending
                                                         : !(key == .modified || key == .created || key == .size))
    }

    @objc func sortAscending(_ sender: Any?) { setSort(key: model.sort.key, ascending: true) }
    @objc func sortDescending(_ sender: Any?) { setSort(key: model.sort.key, ascending: false) }

    @objc func toggleFoldersFirst(_ sender: Any?) {
        model.sort.foldersFirst.toggle()
        Prefs.sort = model.sort
        rebuildOptionsMenu()
    }

    @objc func toggleHidden(_ sender: Any?) { model.filter.showHidden.toggle() }
    @objc func toggleFoldersVisible(_ sender: Any?) { model.filter.foldersAlwaysVisible.toggle() }

    @objc func toggleKeepFilters(_ sender: Any?) {
        model.keepFiltersOnNavigate.toggle()
        rebuildOptionsMenu()
    }

    @objc func toggleSubfolders(_ sender: Any?) {
        model.setRecursive(!model.recursive)
        updateFilterBar()
    }

    @objc func togglePreviewPane(_ sender: Any?) {
        let show = previewItem.isCollapsed
        previewVC.isActive = show
        previewItem.animator().isCollapsed = !show
        Prefs.previewVisible = show
        filterBar.previewButton.state = show ? .on : .off
        if show { previewVC.show(activePane.selectedItems, model: model) }
    }

    @objc func toggleSidebarPane(_ sender: Any?) {
        sidebarItem.animator().isCollapsed.toggle()
    }

    @objc func goBack(_ sender: Any?) { model.goBack() }
    @objc func goForward(_ sender: Any?) { model.goForward() }
    @objc func goUp(_ sender: Any?) { model.goUp() }
    @objc func refresh(_ sender: Any?) { model.reload() }

    @objc func goToPlace(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { navigate(to: url) }
    }

    // MARK: Quick Look

    @objc func toggleQuickLook(_ sender: Any?) {
        guard let panel = QLPreviewPanel.shared() else { return }
        if QLPreviewPanel.sharedPreviewPanelExists() && panel.isVisible {
            panel.orderOut(nil)
        } else if !activePane.selectedItems.isEmpty {
            panel.makeKeyAndOrderFront(nil)
        }
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        quickLookItems = activePane.selectedItems
        panel.dataSource = self
        panel.delegate = self
        panel.reloadData()
        // The panel consumes ←/→ for its own paging before its delegate sees them, so intercept
        // navigation keys first and drive the browser's selection instead (grid wrapping included).
        quickLookKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak panel] event in
            guard let self, let panel, event.window === panel else { return event }
            return self.handleQuickLookKey(event) ? nil : event
        }
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
        if let monitor = quickLookKeyMonitor {
            NSEvent.removeMonitor(monitor)
            quickLookKeyMonitor = nil
        }
    }

    private func handleQuickLookKey(_ event: NSEvent) -> Bool {
        let mods = cleanModifiers(event)
        guard mods.subtracting(.shift).isEmpty else { return false }
        let navigation: Set<UInt16> = [123, 124, 125, 126, 115, 119, 116, 121]
        if navigation.contains(event.keyCode) {
            // With several items selected, ←/→ page through the selection inside the panel.
            if quickLookItems.count > 1 && (event.keyCode == 123 || event.keyCode == 124) { return false }
            activePane.forwardKey(event)
            return true
        }
        if commonKeyAction(event) == .open {
            openSelection(nil)
            return true
        }
        return false
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { quickLookItems.count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        quickLookItems[index].url as NSURL
    }

    /// Fallback for keys the panel passes on (the key monitor above handles navigation).
    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard let event, event.type == .keyDown else { return false }
        return handleQuickLookKey(event)
    }

    func previewPanel(_ panel: QLPreviewPanel!, sourceFrameOnScreenFor item: QLPreviewItem!) -> NSRect {
        guard let url = item.previewItemURL else { return .zero }
        return activePane.screenRect(for: url) ?? .zero
    }

    // MARK: File actions

    private var isEditingText: Bool { view.window?.firstResponder is NSText }

    @objc func renameSelection(_ sender: Any?) {
        guard let item = activePane.selectedItems.first, let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = "Rename “\(item.name)”"
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(string: item.name)
        field.frame = NSRect(x: 0, y: 0, width: 340, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        let prompt = PromptFieldDelegate(confirm: alert.buttons.first, cancel: alert.buttons.last)
        field.delegate = prompt
        promptDelegate = prompt
        alert.beginSheetModal(for: window) { [weak self] response in
            self?.promptDelegate = nil
            guard let self, response == .alertFirstButtonReturn else { return }
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard name != item.name else { return }
            do {
                let newURL = try FileOperations.rename(item.url, to: name, undo: window.undoManager)
                self.model.reload(selecting: [newURL])
            } catch {
                FileOps.present(error, in: window)
            }
        }
        // Select the name without its extension, like Explorer.
        DispatchQueue.main.async {
            let stem = item.isDirectory ? item.name : (item.name as NSString).deletingPathExtension
            field.currentEditor()?.selectedRange = NSRange(location: 0, length: (stem as NSString).length)
        }
    }

    @objc func moveToTrash(_ sender: Any?) {
        let items = activePane.selectedItems
        guard !items.isEmpty else { return }
        // Already in the Trash: there's nowhere further to move them.
        guard !items.contains(where: { Places.isInTrash($0.url) }) else {
            NSSound.beep()
            return
        }
        // Select the next item afterwards, so repeated deletes walk down the list.
        let visible = model.visibleItems
        let indexes = items.compactMap { item in visible.firstIndex(of: item) }
        let next = indexes.max().flatMap { i in
            visible[(i + 1)...].first { !items.contains($0) } ?? visible[..<i].last { !items.contains($0) }
        }
        do {
            try FileOperations.trash(items.map(\.url), undo: view.window?.undoManager)
        } catch {
            FileOps.present(error, in: view.window)
        }
        model.reload(selecting: next.map { [$0.url] } ?? [])
    }

    /// Files dropped on the Trash in the sidebar.
    func trashDropped(_ urls: [URL]) -> Bool {
        let urls = urls.filter { !Places.isInTrash($0) && !Places.isTrash($0) }
        guard !urls.isEmpty else { return false }
        do {
            try FileOperations.trash(urls, undo: view.window?.undoManager)
        } catch {
            FileOps.present(error, in: view.window)
        }
        model.reload()
        return true
    }

    @objc func goToTrash(_ sender: Any?) {
        navigate(to: Places.trash)
    }

    @objc func newFolder(_ sender: Any?) {
        do {
            let url = try FileOperations.newFolder(in: model.location, undo: view.window?.undoManager)
            model.reload(selecting: [url])
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                guard let self, self.activePane.selectedItems.first?.url == url else { return }
                self.renameSelection(nil)
            }
        } catch {
            FileOps.present(error, in: view.window)
        }
    }

    @objc func copy(_ sender: Any?) {
        let urls = activePane.selectedItems.map(\.url)
        guard !urls.isEmpty else { return }
        let pb = FileOps.pasteboard
        pb.clearContents()
        pb.writeObjects(urls as [NSURL])
    }

    @objc func paste(_ sender: Any?) {
        transferFromPasteboard(move: false)
    }

    @objc func moveItemsHere(_ sender: Any?) {
        transferFromPasteboard(move: true)
    }

    private func transferFromPasteboard(move: Bool) {
        let urls = FileOps.fileURLs(from: FileOps.pasteboard)
        guard !urls.isEmpty else {
            NSSound.beep()
            return
        }
        FileOps.transfer(urls, to: model.location, move: move, window: view.window, undo: view.window?.undoManager) { [weak self] done, error in
            guard let self else { return }
            if let error { FileOps.present(error, in: self.view.window) }
            self.model.reload(selecting: done)
        }
    }

    @objc func copyPath(_ sender: Any?) {
        let items = activePane.selectedItems
        let paths = items.isEmpty ? [model.location.path] : items.map(\.path)
        let pb = FileOps.pasteboard
        pb.clearContents()
        pb.setString(paths.joined(separator: "\n"), forType: .string)
    }

    @objc func revealInFinder(_ sender: Any?) {
        let urls = activePane.selectedItems.map(\.url)
        NSWorkspace.shared.activateFileViewerSelecting(urls.isEmpty ? [model.location] : urls)
    }

    @objc func addToSidebar(_ sender: Any?) {
        let folders = activePane.selectedItems.filter(\.isDirectory).map(\.url)
        let targets = folders.isEmpty ? [model.location] : folders
        var pinned = Prefs.pinned
        for url in targets where !pinned.contains(where: { $0.standardizedFileURL == url.standardizedFileURL }) {
            pinned.append(url)
        }
        Prefs.pinned = pinned
    }

    @objc func openSelectionInNewTab(_ sender: Any?) {
        let folders = activePane.selectedItems.compactMap(folderTarget(of:))
        if folders.isEmpty { openInNewTab(model.location) }
        for folder in folders { openInNewTab(folder) }
    }

    // MARK: Drag & drop

    private func dropDecision(for info: NSDraggingInfo, into folder: URL) -> DropPolicy.Operation {
        let urls = FileOps.fileURLs(from: info.draggingPasteboard)
        guard let first = urls.first else { return .none }
        let mask = info.draggingSourceOperationMask
        return DropPolicy.operation(sources: urls, destination: folder, allowsCopy: mask.contains(.copy),
                                    allowsMove: mask.contains(.move) || mask.contains(.generic),
                                    sameVolume: FileOperations.sameVolume(first, folder))
    }

    func dropOperation(for info: NSDraggingInfo, into folder: URL) -> NSDragOperation {
        switch dropDecision(for: info, into: folder) {
        case .none: return []
        case .copy: return .copy
        case .move: return .move
        }
    }

    func performDrop(_ info: NSDraggingInfo, into folder: URL) -> Bool {
        let op = dropDecision(for: info, into: folder)
        guard op != .none else { return false }
        let urls = FileOps.fileURLs(from: info.draggingPasteboard)
        FileOps.transfer(urls, to: folder, move: op == .move, window: view.window, undo: view.window?.undoManager) { [weak self] done, error in
            guard let self else { return }
            if let error { FileOps.present(error, in: self.view.window) }
            let here = folder.standardizedFileURL == self.model.location
            self.model.reload(selecting: here ? done : nil)
        }
        return true
    }

    // MARK: Menus

    func contextMenu() -> NSMenu {
        let items = activePane.selectedItems
        let menu = NSMenu()
        if items.isEmpty {
            menu.add("New Folder", #selector(newFolder(_:)), target: self, symbol: "folder.badge.plus")
            menu.add("Paste", #selector(paste(_:)), target: self, symbol: "doc.on.clipboard")
            menu.separator()
            let viewItem = NSMenuItem(title: "View", action: nil, keyEquivalent: "")
            let viewMenu = NSMenu()
            viewMenu.add("Thumbnails", #selector(showAsGrid(_:)), target: self).state = viewMode == .grid ? .on : .off
            viewMenu.add("Details", #selector(showAsList(_:)), target: self).state = viewMode == .list ? .on : .off
            viewItem.submenu = viewMenu
            menu.addItem(viewItem)
            let sortItem = NSMenuItem(title: "Sort By", action: nil, keyEquivalent: "")
            sortItem.submenu = sortMenu()
            menu.addItem(sortItem)
            menu.add("Filters…", #selector(showFilters(_:)), target: self, symbol: "line.3.horizontal.decrease.circle")
            menu.add("Show Hidden Files", #selector(toggleHidden(_:)), target: self).state =
                model.filter.showHidden ? .on : .off
            menu.separator()
            menu.add("Copy Path", #selector(copyPath(_:)), target: self)
            menu.add("Add to Sidebar", #selector(addToSidebar(_:)), target: self, symbol: "pin")
            menu.add("Refresh", #selector(refresh(_:)), target: self, symbol: "arrow.clockwise")
            return menu
        }

        let single = items.count == 1 ? items[0] : nil
        menu.add("Open", #selector(openSelection(_:)), target: self)
        if let single, !single.isDirectory {
            let apps = NSWorkspace.shared.urlsForApplications(toOpen: single.url)
            if !apps.isEmpty {
                let openWith = NSMenuItem(title: "Open With", action: nil, keyEquivalent: "")
                let sub = NSMenu()
                let defaultApp = NSWorkspace.shared.urlForApplication(toOpen: single.url)
                for app in apps.prefix(20) {
                    var title = FileManager.default.displayName(atPath: app.path)
                    if app == defaultApp { title += " (default)" }
                    let item = sub.add(title, #selector(openWithApp(_:)), target: self, represented: app)
                    let icon = NSWorkspace.shared.icon(forFile: app.path)
                    icon.size = NSSize(width: 16, height: 16)
                    item.image = icon
                }
                openWith.submenu = sub
                menu.addItem(openWith)
            }
        }
        if items.contains(where: \.isDirectory) {
            menu.add("Open in New Tab", #selector(openSelectionInNewTab(_:)), target: self)
        }
        if let single, single.isPackage {
            menu.add("Show Package Contents", #selector(showPackageContents(_:)), target: self)
        }
        menu.add("Quick Look", #selector(toggleQuickLook(_:)), target: self, symbol: "eye")
        menu.separator()

        if let file = single ?? items.first(where: { !$0.isDirectory }), !file.isDirectory {
            let label = file.ext.isEmpty ? "Files Without Extension" : ".\(file.ext) Files"
            menu.add("Show Only \(label)", #selector(showOnlyExtension(_:)), target: self, represented: file.ext,
                     symbol: "line.3.horizontal.decrease.circle")
            menu.add("Hide \(label)", #selector(hideExtension(_:)), target: self, represented: file.ext,
                     symbol: "eye.slash")
            if file.kind != .other {
                menu.add("Show Only \(file.kind.title)", #selector(showOnlyKind(_:)), target: self,
                         represented: file.kind.rawValue, symbol: file.kind.symbolName)
            }
            menu.separator()
        }

        menu.add("Rename…", #selector(renameSelection(_:)), target: self).isEnabled = single != nil
        menu.add("Move to Trash", #selector(moveToTrash(_:)), key: "\u{8}", mods: [], target: self, symbol: "trash")
        menu.separator()
        menu.add("Copy", #selector(copy(_:)), target: self, symbol: "doc.on.doc")
        menu.add("Copy Path", #selector(copyPath(_:)), target: self)
        menu.add("Show in Finder", #selector(revealInFinder(_:)), target: self, symbol: "finder")
        if items.contains(where: \.isDirectory) {
            menu.add("Add to Sidebar", #selector(addToSidebar(_:)), target: self, symbol: "pin")
        }
        return menu
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let selection = activePane.selectedItems
        switch item.action {
        case #selector(showAsGrid(_:)): item.state = viewMode == .grid ? .on : .off
        case #selector(showAsList(_:)): item.state = viewMode == .list ? .on : .off
        case #selector(toggleHidden(_:)): item.state = model.filter.showHidden ? .on : .off
        case #selector(toggleFoldersVisible(_:)): item.state = model.filter.foldersAlwaysVisible ? .on : .off
        case #selector(toggleKeepFilters(_:)): item.state = model.keepFiltersOnNavigate ? .on : .off
        case #selector(toggleSubfolders(_:)): item.state = model.recursive ? .on : .off
        case #selector(toggleFoldersFirst(_:)): item.state = model.sort.foldersFirst ? .on : .off
        case #selector(sortAscending(_:)): item.state = model.sort.ascending ? .on : .off
        case #selector(sortDescending(_:)): item.state = model.sort.ascending ? .off : .on
        case #selector(sortBy(_:)):
            item.state = (item.representedObject as? String) == model.sort.key.rawValue ? .on : .off
        case #selector(togglePreviewPane(_:)):
            item.title = previewItem.isCollapsed ? "Show Preview Pane" : "Hide Preview Pane"
        case #selector(toggleSidebarPane(_:)):
            item.title = sidebarItem.isCollapsed ? "Show Sidebar" : "Hide Sidebar"
        case #selector(goBack(_:)): return model.canGoBack
        case #selector(goForward(_:)): return model.canGoForward
        case #selector(goUp(_:)): return model.canGoUp
        case #selector(clearAllFilters(_:)): return model.filter.hasActiveFilters || model.recursive
        case #selector(openSelection(_:)), #selector(toggleQuickLook(_:)):
            return !selection.isEmpty
        case #selector(copy(_:)):
            return !selection.isEmpty
        case #selector(moveToTrash(_:)):
            return !selection.isEmpty && !isEditingText && !selection.contains { Places.isInTrash($0.url) }
        case #selector(renameSelection(_:)):
            return selection.count == 1 && !isEditingText
        case #selector(paste(_:)), #selector(moveItemsHere(_:)):
            return FileOps.pasteboard.canReadObject(forClasses: [NSURL.self],
                                                      options: [.urlReadingFileURLsOnly: true])
        case #selector(smallerIcons(_:)): return viewMode == .grid
        default: break
        }
        return true
    }
}
