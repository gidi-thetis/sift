import Foundation
import Testing
@testable import SiftCore

// MARK: - Glob / regex

@Suite struct GlobTests {
    func names(_ pattern: String, mode: PatternMode = .glob, caseSensitive: Bool = false,
               in list: [String]) -> [String] {
        let m = NameMatcher(pattern: pattern, mode: mode, caseSensitive: caseSensitive)
        return list.filter { m.matches(name: ($0 as NSString).lastPathComponent, relativePath: $0) }
    }

    let files = ["IMG_0001.JPG", "IMG_0002.jpg", "photo.png", "notes.txt", "Report 2024.pdf",
                 "archive.tar.gz", "README", "thumb_IMG_0001.jpg", "a[1].txt"]

    @Test func extensionGlobIsCaseInsensitive() {
        #expect(names("*.jpg", in: files) == ["IMG_0001.JPG", "IMG_0002.jpg", "thumb_IMG_0001.jpg"])
    }

    @Test func caseSensitiveGlob() {
        #expect(names("*.jpg", caseSensitive: true, in: files) == ["IMG_0002.jpg", "thumb_IMG_0001.jpg"])
    }

    @Test func multiplePatternsAndExclusion() {
        #expect(names("*.jpg;*.png;!thumb*", in: files) == ["IMG_0001.JPG", "IMG_0002.jpg", "photo.png"])
    }

    @Test func excludeOnly() {
        #expect(names("!*.jpg", in: files).count == files.count - 3)
    }

    @Test func braces() {
        #expect(names("*.{png,txt}", in: files) == ["photo.png", "notes.txt", "a[1].txt"])
    }

    @Test func questionMarkAndSets() {
        #expect(names("IMG_000?.*", in: files) == ["IMG_0001.JPG", "IMG_0002.jpg"])
        #expect(names("IMG_000[2-9].*", in: files) == ["IMG_0002.jpg"])
        #expect(names("IMG_000[!1].*", in: files) == ["IMG_0002.jpg"])
    }

    @Test func plainTextWithoutWildcardsIsSubstring() {
        #expect(names("report", in: files) == ["Report 2024.pdf"])
        #expect(names("img", in: files) == ["IMG_0001.JPG", "IMG_0002.jpg", "thumb_IMG_0001.jpg"])
    }

    @Test func escapedBracketIsLiteral() {
        #expect(names("a\\[1].txt", in: files) == ["a[1].txt"])
    }

    @Test func pathGlobs() {
        let paths = ["src/main.swift", "src/ui/view.swift", "test/a.swift", "top.swift", "src/readme.md"]
        #expect(names("src/*.swift", in: paths) == ["src/main.swift"])
        #expect(names("src/**/*.swift", in: paths) == ["src/main.swift", "src/ui/view.swift"])
        #expect(names("**/*.swift", in: paths) == ["src/main.swift", "src/ui/view.swift", "test/a.swift", "top.swift"])
        // without a slash, globs match the file name at any depth
        #expect(names("*.md", in: paths) == ["src/readme.md"])
    }

    @Test func regexMode() {
        #expect(names("^IMG_\\d{4}\\.", mode: .regex, in: files) == ["IMG_0001.JPG", "IMG_0002.jpg"])
        #expect(names("\\.(txt|pdf)$", mode: .regex, in: files) == ["notes.txt", "Report 2024.pdf", "a[1].txt"])
    }

    @Test func invalidRegexReportsErrorAndMatchesAll() {
        let m = NameMatcher(pattern: "([a-", mode: .regex, caseSensitive: false)
        #expect(m.error != nil)
        #expect(m.matches(name: "anything", relativePath: "anything"))
    }

    @Test func textModeTreatsWildcardsLiterally() {
        #expect(names("[1]", mode: .text, in: files) == ["a[1].txt"])
    }

    @Test func splitRespectsBracesAndBrackets() {
        #expect(Glob.split("*.{a;b};x[;]y; z ") == ["*.{a;b}", "x[;]y", "z"])
    }
}

// MARK: - Filters

@Suite struct FilterTests {
    let now = ISO8601DateFormatter().date(from: "2026-12-22T12:00:00Z")!
    var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        c.firstWeekday = 2
        return c
    }

    func day(_ s: String) -> Date { ISO8601DateFormatter().date(from: s + "T10:00:00Z")! }

    var items: [FileItem] {
        [
            FileItem(name: "Photos", isDirectory: true, modified: day("2020-01-01")),
            FileItem(name: "a.jpg", size: 2_000_000, modified: day("2026-12-22"), created: day("2026-01-05")),
            FileItem(name: "b.JPG", size: 10_000, modified: day("2026-12-21")),
            FileItem(name: "c.png", size: 500_000, modified: day("2026-11-03")),
            FileItem(name: "d.txt", size: 0, modified: day("2019-06-01")),
            FileItem(name: "Makefile", size: 300, modified: day("2026-12-10")),
            FileItem(name: ".hidden", size: 10, modified: day("2026-12-22")),
        ]
    }

    func visible(_ f: FilterState, recursive: Bool = false) -> [String] {
        let snap = f.snapshot(recursive: recursive, now: now, calendar: cal)
        return items.filter { snap.matches($0) }.map(\.name)
    }

    @Test func hiddenFilesFollowToggle() {
        let f = FilterState()
        #expect(!visible(f).contains(".hidden"))
        f.showHidden = true
        #expect(visible(f).contains(".hidden"))
    }

    @Test func extensionCheckboxesAreCaseInsensitiveAndKeepFolders() {
        let f = FilterState()
        f.extensions = ["jpg"]
        #expect(visible(f) == ["Photos", "a.jpg", "b.JPG"])
        f.foldersAlwaysVisible = false
        #expect(visible(f) == ["a.jpg", "b.JPG"])
    }

    @Test func excludedExtensions() {
        let f = FilterState()
        f.foldersAlwaysVisible = false
        f.extensions = ["jpg", ""]
        f.excludeExtensions = true
        #expect(visible(f) == ["Photos", "c.png", "d.txt"])
    }

    @Test func kinds() {
        let f = FilterState()
        f.kinds = [.image]
        #expect(visible(f) == ["Photos", "a.jpg", "b.JPG", "c.png"])
    }

    @Test func sizeBucketsAndRange() {
        let f = FilterState()
        f.foldersAlwaysVisible = false
        f.sizeBuckets = [.empty, .tiny]
        #expect(visible(f) == ["b.JPG", "d.txt", "Makefile"])
        f.sizeBuckets = []
        f.sizeRange = SizeRange(min: 400_000, max: 3_000_000)
        #expect(visible(f) == ["a.jpg", "c.png"])
    }

    @Test func dateBuckets() {
        let f = FilterState()
        f.foldersAlwaysVisible = false
        f.modifiedBuckets = [.today, .yesterday]
        #expect(visible(f) == ["a.jpg", "b.JPG"])
        f.modifiedBuckets = [.older]
        #expect(visible(f) == ["Photos", "d.txt"])
    }

    @Test func dateRangeIsInclusiveOfWholeDays() {
        let f = FilterState()
        f.foldersAlwaysVisible = false
        f.modifiedRange = DateRange(from: day("2026-11-03"), to: day("2026-12-10"))
        #expect(visible(f) == ["c.png", "Makefile"])
    }

    @Test func createdDateMissingFailsActiveFilter() {
        let f = FilterState()
        f.foldersAlwaysVisible = false
        f.createdRange = DateRange(from: day("2026-01-01"))
        #expect(visible(f) == ["a.jpg"])
    }

    @Test func recursiveModeFiltersFoldersToo() {
        let f = FilterState()
        f.pattern = "*.jpg"
        #expect(visible(f, recursive: false) == ["Photos", "a.jpg", "b.JPG"])
        #expect(visible(f, recursive: true) == ["a.jpg", "b.JPG"])
    }

    @Test func facetCountsIgnoreTheirOwnFacet() {
        let f = FilterState()
        f.extensions = ["png"]
        f.sizeBuckets = [.small, .medium]
        let snap = f.snapshot(recursive: false, now: now, calendar: cal)
        let base = items.filter { !$0.isDirectory && snap.matches($0, excluding: .ext) }
        let rows = Facets.extensions(in: base, selected: f.extensions)
        #expect(rows.map(\.id) == ["jpg", "png"])
        #expect(rows.map(\.count) == [1, 1])
    }

    @Test func summaries() {
        let f = FilterState()
        f.extensions = ["png", "jpg"]
        #expect(f.summary(.ext) == "Ext: jpg, png")
        f.pattern = "^a"
        f.patternMode = .regex
        #expect(f.summary(.name) == "Name: regex ^a")
        #expect(f.activeFacets == [.name, .ext])
        f.clearAll()
        #expect(!f.hasActiveFilters)
    }

    @Test func nameGroups() {
        #expect(NameGroup.of("123") == .digits)
        #expect(NameGroup.of("Éclair") == .aToH)
        #expect(NameGroup.of("zeta") == .qToZ)
        #expect(NameGroup.of("_x") == .other)
    }

    @Test func sizeBucketBoundaries() {
        #expect(SizeBucket.of(0) == .empty)
        #expect(SizeBucket.of(15_999) == .tiny)
        #expect(SizeBucket.of(16_000) == .small)
        #expect(SizeBucket.of(5_000_000_000) == .gigantic)
    }
}

// MARK: - Sorting

@Suite struct SortingTests {
    let items = [
        FileItem(name: "file10.txt", size: 5),
        FileItem(name: "file2.txt", size: 50),
        FileItem(name: "Zeta", isDirectory: true),
        FileItem(name: "alpha", isDirectory: true),
        FileItem(name: "b.md", size: nil),
    ]

    @Test func naturalNameSortWithFoldersFirst() {
        #expect(items.sorted(using: SortSpec()).map(\.name) == ["alpha", "Zeta", "b.md", "file2.txt", "file10.txt"])
    }

    @Test func descendingSizeKeepsFoldersFirst() {
        let spec = SortSpec(key: .size, ascending: false)
        #expect(items.sorted(using: spec).map(\.name) == ["alpha", "Zeta", "file2.txt", "file10.txt", "b.md"])
    }

    @Test func foldersMixedWhenDisabled() {
        let spec = SortSpec(key: .name, ascending: true, foldersFirst: false)
        #expect(items.sorted(using: spec).map(\.name) == ["alpha", "b.md", "file2.txt", "file10.txt", "Zeta"])
    }
}

// MARK: - Grid navigation

@Suite struct GridNavigatorTests {
    // 10 items in 4 columns:
    //  0 1 2 3
    //  4 5 6 7
    //  8 9
    func t(_ from: Int?, _ m: GridMove) -> Int? {
        GridNavigator.target(from: from, move: m, count: 10, columns: 4)
    }

    @Test func rightAtEndOfRowWrapsToNextRow() {
        #expect(t(3, .right) == 4)
        #expect(t(7, .right) == 8)
        #expect(t(9, .right) == 9)
    }

    @Test func leftAtStartOfRowWrapsToPreviousRow() {
        #expect(t(4, .left) == 3)
        #expect(t(0, .left) == 0)
    }

    @Test func upAndDown() {
        #expect(t(5, .up) == 1)
        #expect(t(1, .up) == 1)
        #expect(t(1, .down) == 5)
        #expect(t(5, .down) == 9)
        // nothing directly below, but a partial row exists → last item
        #expect(t(6, .down) == 9)
        #expect(t(9, .down) == 9)
    }

    @Test func noSelectionStartsAtFirstOrLast() {
        #expect(t(nil, .right) == 0)
        #expect(t(nil, .down) == 0)
        #expect(t(nil, .end) == 9)
    }

    @Test func paging() {
        #expect(t(1, .pageDown(rows: 2)) == 9)
        #expect(t(2, .pageDown(rows: 2)) == 9)
        #expect(t(9, .pageUp(rows: 1)) == 5)
        #expect(t(5, .pageUp(rows: 5)) == 1)
    }

    @Test func emptyGrid() {
        #expect(GridNavigator.target(from: nil, move: .right, count: 0, columns: 4) == nil)
    }
}

// MARK: - Loading from disk

@Suite struct LoaderTests {
    @Test func listsAndRecursesRealFolder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sift-test-\(UUID().uuidString)")
        let sub = root.appendingPathComponent("sub/deeper")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("hi".utf8).write(to: root.appendingPathComponent("top.txt"))
        try Data(repeating: 0, count: 2048).write(to: sub.appendingPathComponent("deep.PNG"))
        try Data().write(to: root.appendingPathComponent(".secret"))

        let flat = try DirectoryLoader.list(root).sorted(using: SortSpec())
        #expect(flat.map(\.name) == ["sub", ".secret", "top.txt"])
        #expect(flat[0].isDirectory && flat[0].size == nil)
        #expect(flat[1].isHidden)
        #expect(flat[2].size == 2 && flat[2].ext == "txt" && flat[2].kind == .document)

        var result: [FileItem] = []
        DirectoryLoader.enumerate(root: root, includeHidden: false, limit: 100, token: CancelToken()) { items, done, _ in
            if done { result = items }
        }
        let deep = try #require(result.first { $0.name == "deep.PNG" })
        #expect(deep.relativeDir == "sub/deeper")
        #expect(deep.relativePath == "sub/deeper/deep.PNG")
        #expect(deep.ext == "png" && deep.kind == .image)
        #expect(!result.contains { $0.name == ".secret" })
    }
}
