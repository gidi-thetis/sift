import Combine
import Foundation

/// State of one browser window: location, history, loaded items, filters and sort order.
/// Main-thread only; loading happens on a background queue.
public final class BrowserModel {
    public static var recursiveLimit = 250_000

    public private(set) var location: URL
    public private(set) var allItems: [FileItem] = []
    public private(set) var visibleItems: [FileItem] = []
    public let filter: FilterState
    public var sort: SortSpec {
        didSet {
            guard sort != oldValue else { return }
            sortedAll = allItems.sorted(using: sort)
            applyFilters()
        }
    }
    /// "Include subfolders": flatten the whole tree under `location`.
    public private(set) var recursive = false
    /// When false, navigating to another folder clears the filter criteria (like Explorer).
    public var keepFiltersOnNavigate = false
    public private(set) var isLoading = false
    public private(set) var loadError: String?
    /// The last load failed because macOS denied access (e.g. the Trash without Full Disk Access).
    public private(set) var loadErrorIsPermission = false
    public private(set) var truncated = false

    /// Called after `visibleItems` changes. `selectionHint`: nil = keep the current selection,
    /// [] = clear it and scroll to the top, otherwise select (and reveal) these URLs.
    public var onItemsChanged: ((_ selectionHint: [URL]?) -> Void)?
    public var onLocationChanged: (() -> Void)?
    public var onLoadingChanged: (() -> Void)?

    private var backStack: [URL] = []
    private var forwardStack: [URL] = []
    private var sortedAll: [FileItem] = []
    private var displayedLocation: URL?
    private var token: CancelToken?
    private var watcher: DirectoryWatcher?
    private var cancellables = Set<AnyCancellable>()
    private var applyScheduled = false
    private var pendingSelection: [URL]?
    private var scanIncludedHidden = false

    public init(location: URL, filter: FilterState = FilterState(), sort: SortSpec = SortSpec()) {
        self.location = location.standardizedFileURL
        self.filter = filter
        self.sort = sort
        filter.objectWillChange
            .sink { [weak self] _ in self?.scheduleApply() }
            .store(in: &cancellables)
    }

    public var canGoBack: Bool { !backStack.isEmpty }
    public var canGoForward: Bool { !forwardStack.isEmpty }
    public var canGoUp: Bool { location.path != "/" }
    public var isFiltered: Bool { visibleItems.count != allItems.filter { filter.showHidden || !$0.isHidden }.count }

    public func start() {
        navigate(to: location, addToHistory: false)
    }

    public func navigate(to url: URL, selecting: [URL] = [], addToHistory: Bool = true) {
        let url = url.standardizedFileURL
        if addToHistory, url != location {
            backStack.append(location)
            forwardStack.removeAll()
        }
        location = url
        if !keepFiltersOnNavigate {
            filter.clearAll()
            recursive = false
        }
        pendingSelection = selecting
        watcher = DirectoryWatcher(url: url) { [weak self] in
            self?.reload()
        }
        onLocationChanged?()
        load()
    }

    public func goBack() {
        guard let previous = backStack.popLast() else { return }
        let from = location
        forwardStack.append(from)
        navigate(to: previous, selecting: [from], addToHistory: false)
    }

    public func goForward() {
        guard let next = forwardStack.popLast() else { return }
        let from = location
        backStack.append(from)
        navigate(to: next, selecting: [from], addToHistory: false)
    }

    public func goUp() {
        guard canGoUp else { return }
        let child = location
        navigate(to: location.deletingLastPathComponent(), selecting: [child])
    }

    public func setRecursive(_ on: Bool) {
        guard on != recursive else { return }
        recursive = on
        onLocationChanged?()
        pendingSelection = []
        load()
    }

    /// Re-reads the folder. `selecting` nil keeps the current selection.
    public func reload(selecting: [URL]? = nil) {
        if let selecting { pendingSelection = selecting }
        load()
    }

    /// Items that pass every filter except `facet`, used for the counts in a facet's checkbox list.
    /// Folders that bypass filtering are left out.
    public func facetBase(excluding facet: FilterFacet) -> [FileItem] {
        let snap = filter.snapshot(recursive: recursive)
        return allItems.filter { item in
            if snap.foldersBypass && item.isDirectory { return false }
            return snap.matches(item, excluding: facet)
        }
    }

    public func applyFilters(selectionHint: [URL]? = nil) {
        let snap = filter.snapshot(recursive: recursive)
        visibleItems = sortedAll.filter { snap.matches($0) }
        onItemsChanged?(selectionHint.map(resolve))
    }

    /// Maps URLs to the listed items they name, so "…/New Folder" selects the item "…/New Folder/"
    /// and a path spelled through a symlink still matches.
    func resolve(_ urls: [URL]) -> [URL] {
        guard !urls.isEmpty else { return urls }
        var byPath: [String: URL] = [:]
        for item in visibleItems { byPath[Self.pathKey(item.url)] = item.url }
        return urls.map { byPath[Self.pathKey($0)] ?? $0 }
    }

    private static func pathKey(_ url: URL) -> String {
        url.standardizedFileURL.path
    }

    // MARK: - Private

    private func scheduleApply() {
        guard !applyScheduled else { return }
        applyScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.applyScheduled = false
            if self.recursive && self.filter.showHidden != self.scanIncludedHidden {
                self.load()
                return
            }
            // A navigation is in flight: the load completion applies filters to the new folder.
            if self.isLoading && self.displayedLocation != self.location { return }
            self.applyFilters()
        }
    }

    private func takePendingSelection() -> [URL]? {
        defer { pendingSelection = nil }
        return pendingSelection
    }

    private func load() {
        token?.cancel()
        let token = CancelToken()
        self.token = token
        let url = location
        let recursive = self.recursive
        let includeHidden = filter.showHidden
        let spec = sort
        scanIncludedHidden = includeHidden
        isLoading = true
        loadError = nil
        loadErrorIsPermission = false
        truncated = false
        onLoadingChanged?()

        if recursive {
            allItems = []
            sortedAll = []
            displayedLocation = url
            applyFilters(selectionHint: takePendingSelection())
        } else if displayedLocation != url {
            // Keep the old listing for fast loads; blank it if the new folder is slow to read.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                guard let self, self.token === token, self.isLoading, self.displayedLocation != url else { return }
                self.allItems = []
                self.sortedAll = []
                self.visibleItems = []
                self.displayedLocation = url
                self.onItemsChanged?([])
            }
        }

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            if recursive {
                DirectoryLoader.enumerate(root: url, includeHidden: includeHidden,
                                          limit: BrowserModel.recursiveLimit, token: token) { items, finished, truncated in
                    let sorted = items.sorted(using: spec)
                    DispatchQueue.main.async {
                        guard let self, self.token === token else { return }
                        self.allItems = items
                        self.sortedAll = spec == self.sort ? sorted : items.sorted(using: self.sort)
                        if finished {
                            self.isLoading = false
                            self.truncated = truncated
                        }
                        self.applyFilters(selectionHint: self.takePendingSelection())
                        self.onLoadingChanged?()
                    }
                }
            } else {
                let result = Result { try DirectoryLoader.list(url) }
                let sorted = (try? result.get())?.sorted(using: spec)
                DispatchQueue.main.async {
                    guard let self, self.token === token else { return }
                    self.isLoading = false
                    self.displayedLocation = url
                    switch result {
                    case let .success(items):
                        self.allItems = items
                        self.sortedAll = (spec == self.sort ? sorted : nil) ?? items.sorted(using: self.sort)
                    case let .failure(error):
                        self.allItems = []
                        self.sortedAll = []
                        self.loadError = Self.describe(error, url: url)
                        self.loadErrorIsPermission = Self.isPermission(error)
                    }
                    self.applyFilters(selectionHint: self.takePendingSelection())
                    self.onLoadingChanged?()
                }
            }
        }
    }

    static func isPermission(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain && ns.code == NSFileReadNoPermissionError { return true }
        let posix = (ns.domain == NSPOSIXErrorDomain ? ns : ns.userInfo[NSUnderlyingErrorKey] as? NSError)
        return posix?.domain == NSPOSIXErrorDomain && (posix?.code == Int(EPERM) || posix?.code == Int(EACCES))
    }

    private static func describe(_ error: Error, url: URL) -> String {
        let ns = error as NSError
        if isPermission(error) {
            return "You don't have permission to view “\(url.lastPathComponent)”."
        }
        if ns.domain == NSCocoaErrorDomain && ns.code == NSFileReadNoSuchFileError {
            return "“\(url.path)” doesn't exist."
        }
        return ns.localizedDescription
    }
}
