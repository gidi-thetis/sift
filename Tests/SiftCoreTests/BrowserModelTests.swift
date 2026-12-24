import Foundation
import Testing
@testable import SiftCore

/// BrowserModel delivers results on the main queue, so these run on the main actor and wait.
@MainActor
@Suite(.serialized) struct BrowserModelTests {
    let tmp: TempDir
    var hints: [[URL]?] = []

    init() throws {
        tmp = try TempDir()
        try tmp.file("b.txt", "bb")
        try tmp.file("a.jpg", String(repeating: "x", count: 5000))
        try tmp.file("c.png", "c")
        try tmp.file(".hidden")
        try tmp.file("Photos/deep/nested.jpg")
        try tmp.file("Photos/.secret.jpg")
        try tmp.file("Docs/readme.md")
    }

    func wait(_ what: String = "condition", timeout: Double = 5, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { Issue.record("Timed out waiting for \(what)"); return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    func loaded(_ m: BrowserModel) async throws {
        try await wait("load") { !m.isLoading }
        try await Task.sleep(nanoseconds: 50_000_000)
    }

    func names(_ m: BrowserModel) -> [String] { m.visibleItems.map(\.name) }

    func make() async throws -> (BrowserModel, HintLog) {
        let m = BrowserModel(location: tmp.url)
        let log = HintLog()
        m.onItemsChanged = { log.hints.append($0) }
        m.start()
        try await loaded(m)
        return (m, log)
    }

    final class HintLog { var hints: [[URL]?] = [] }

    @Test func loadsSortedWithFoldersFirstAndHidesHidden() async throws {
        let (m, log) = try await make()
        #expect(names(m) == ["Docs", "Photos", "a.jpg", "b.txt", "c.png"])
        #expect(m.allItems.count == 6)
        #expect(log.hints.last == .some([]))       // fresh folder: clear selection, scroll to top
        m.filter.showHidden = true
        try await wait { m.visibleItems.count == 6 }
    }

    @Test func historyAndUpSelectTheFolderYouCameFrom() async throws {
        let (m, log) = try await make()
        let photos = tmp.url.appendingPathComponent("Photos")
        m.navigate(to: photos)
        try await loaded(m)
        #expect(names(m) == ["deep"])
        #expect(m.canGoBack && !m.canGoForward)
        m.goUp()
        try await loaded(m)
        #expect(m.location.path == tmp.url.path)
        #expect(log.hints.last == .some([photos.standardizedFileURL]))
        m.goBack()
        try await loaded(m)
        #expect(m.location.lastPathComponent == "Photos")
        #expect(m.canGoForward)
        m.goForward()
        try await loaded(m)
        #expect(m.location.path == tmp.url.path)
        m.navigate(to: tmp.url.appendingPathComponent("Docs"))
        try await loaded(m)
        #expect(!m.canGoForward) // a new navigation clears forward history
    }

    /// Like the app: open a folder from the listing, go up, and the hint must name a listed item.
    @Test func goingUpSelectsAListedItem() async throws {
        let (m, log) = try await make()
        let photos = try #require(m.visibleItems.first { $0.name == "Photos" })
        m.navigate(to: photos.url)
        try await loaded(m)
        m.goUp()
        try await loaded(m)
        let hint = try #require(log.hints.last ?? nil)
        #expect(hint == [photos.url], "hint \(hint) vs item \(photos.url)")
        m.navigate(to: photos.url)
        try await loaded(m)
        m.goBack()
        try await loaded(m)
        #expect(log.hints.last == .some([photos.url]))
    }

    /// A hint spelled without the trailing slash (or through a symlink) still selects the item.
    @Test func selectionHintsMatchListedItemsByPath() async throws {
        let (m, log) = try await make()
        try FileManager.default.createDirectory(at: tmp.url.appendingPathComponent("Fresh"), withIntermediateDirectories: false)
        let bare = URL(fileURLWithPath: tmp.url.path + "/Fresh", isDirectory: false)
        m.reload(selecting: [bare])
        try await loaded(m)
        let item = try #require(m.visibleItems.first { $0.name == "Fresh" })
        #expect(log.hints.last == .some([item.url]))
        let viaPrivate = URL(fileURLWithPath: DirectoryLoader.realPath(tmp.url.path) + "/b.txt")
        m.reload(selecting: [viaPrivate])
        try await loaded(m)
        #expect(log.hints.last == .some([tmp.url.appendingPathComponent("b.txt")]))
    }

    @Test func filtersResetOnNavigationUnlessKept() async throws {
        let (m, _) = try await make()
        m.filter.extensions = ["jpg"]
        try await wait { names(m) == ["Docs", "Photos", "a.jpg"] }
        m.navigate(to: tmp.url.appendingPathComponent("Docs"))
        try await loaded(m)
        #expect(!m.filter.hasActiveFilters)
        m.keepFiltersOnNavigate = true
        m.filter.extensions = ["jpg"]
        m.goBack()
        try await loaded(m)
        #expect(m.filter.extensions == ["jpg"])
        #expect(names(m) == ["Docs", "Photos", "a.jpg"])
    }

    @Test func subfoldersModeFlattensTreeAndNavigationTurnsItOff() async throws {
        let (m, _) = try await make()
        m.filter.pattern = "**/*.jpg"
        m.setRecursive(true)
        try await loaded(m)
        #expect(Set(names(m)) == ["a.jpg", "nested.jpg"])
        #expect(m.visibleItems.first { $0.name == "nested.jpg" }?.relativeDir == "Photos/deep")
        // Hidden files are skipped while scanning; turning them on rescans.
        m.filter.showHidden = true
        try await wait("rescan with hidden files") { Set(names(m)) == ["a.jpg", "nested.jpg", ".secret.jpg"] }
        m.navigate(to: tmp.url.appendingPathComponent("Docs"))
        try await loaded(m)
        #expect(!m.recursive)
    }

    @Test func picksUpFilesCreatedAndDeletedOutsideTheApp() async throws {
        let (m, _) = try await make()
        let new = try tmp.file("zzz-new.txt")
        try await wait("new file to appear") { names(m).contains("zzz-new.txt") }
        try FileManager.default.removeItem(at: new)
        try await wait("file to disappear") { !names(m).contains("zzz-new.txt") }
    }

    @Test func reportsMissingAndUnreadableFolders() async throws {
        let (m, _) = try await make()
        m.navigate(to: tmp.url.appendingPathComponent("nope"))
        try await loaded(m)
        #expect(m.loadError?.contains("doesn't exist") == true)
        #expect(!m.loadErrorIsPermission)
        #expect(m.visibleItems.isEmpty)

        let locked = try tmp.dir("locked")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        m.navigate(to: locked)
        try await loaded(m)
        #expect(m.loadError?.contains("permission") == true)
        #expect(m.loadErrorIsPermission)
    }

    @Test func sortChangesReorder() async throws {
        let (m, _) = try await make()
        m.sort = SortSpec(key: .size, ascending: false, foldersFirst: false)
        #expect(names(m).prefix(3) == ["a.jpg", "b.txt", "c.png"])
        m.sort = SortSpec(key: .name, ascending: false, foldersFirst: true)
        #expect(names(m) == ["Photos", "Docs", "c.png", "b.txt", "a.jpg"])
    }

    @Test func reloadPassesSelectionHint() async throws {
        let (m, log) = try await make()
        let b = tmp.url.appendingPathComponent("b.txt")
        m.reload(selecting: [b])
        try await loaded(m)
        #expect(log.hints.last == .some([b]))
        m.reload()
        try await loaded(m)
        #expect(log.hints.last == .some(nil)) // keep whatever is selected
    }

    @Test func facetCountsLeaveOutBypassedFolders() async throws {
        let (m, _) = try await make()
        m.filter.extensions = ["png"]
        try await wait { names(m) == ["Docs", "Photos", "c.png"] }
        let kinds = Facets.kinds(in: m.facetBase(excluding: .kind), selected: [])
        #expect(kinds.map(\.id) == [.image])
        let exts = Facets.extensions(in: m.facetBase(excluding: .ext), selected: m.filter.extensions)
        #expect(Set(exts.map(\.id)) == ["jpg", "txt", "png"])
    }
}
