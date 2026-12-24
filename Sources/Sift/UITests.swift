import AppKit
import Quartz
import SiftCore

/// End-to-end checks that drive a real browser window with synthesized keys, clicks and drops,
/// then look at the window and the disk. Run with `scripts/ui_tests.sh`, which launches
///
///     Sift --ui-tests WORKDIR [--only NAME]
///
/// Everything happens inside WORKDIR: the fixture folder, a stand-in Trash, a private clipboard
/// and a separate defaults domain, so the user's files, Trash, clipboard and settings are untouched.
@MainActor
final class UITestRunner {
    struct Failure: Error, CustomStringConvertible { let description: String }

    static func setUp(workDir: URL) -> URL {
        let fm = FileManager.default
        try? fm.removeItem(at: workDir)
        let root = workDir.appendingPathComponent("fixture", isDirectory: true)
        let trash = workDir.appendingPathComponent("FakeTrash", isDirectory: true)
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        try? fm.createDirectory(at: trash, withIntermediateDirectories: true)
        Places.trashOverride = trash
        FileOperations.trashItem = { url in
            let dest = FileOperations.uniqueDestination(for: url.lastPathComponent, in: trash, suffix: " trashed")
            try FileManager.default.moveItem(at: url, to: dest)
            return dest
        }
        FileOps.pasteboard = NSPasteboard(name: .init("local.sift.uitests.\(ProcessInfo.processInfo.processIdentifier)"))
        Prefs.reset()
        buildFixture(at: root)
        return root
    }

    private let root: URL
    private let trash: URL
    private let wc: BrowserWindowController
    private let only: String?
    private var browser: BrowserViewController { wc.browser }
    private var window: NSWindow { wc.window! }
    private var model: BrowserModel { browser.model }

    init(root: URL, controller: BrowserWindowController, only: String?) {
        self.root = root
        trash = root.deletingLastPathComponent().appendingPathComponent("FakeTrash", isDirectory: true)
        wc = controller
        self.only = only
    }

    // MARK: Running

    func run() {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            await becomeActive()
            var passed = 0
            var failed: [String] = []
            let clipboard = NSPasteboard.general.changeCount
            for (name, body) in tests where only.map({ name.localizedCaseInsensitiveContains($0) }) ?? true {
                do {
                    try await reset()
                    try await body()
                    passed += 1
                    print("PASS  \(name)")
                } catch {
                    failed.append(name)
                    print("FAIL  \(name)\n      \(error)")
                }
                fflush(stdout)
            }
            if only == nil {
                if NSPasteboard.general.changeCount == clipboard {
                    passed += 1
                    print("PASS  the system clipboard was never touched")
                } else {
                    failed.append("clipboard")
                    print("FAIL  the system clipboard was changed")
                }
            }
            print("UITESTS: \(passed) passed, \(failed.count) failed")
            fflush(stdout)
            FileOps.pasteboard.releaseGlobally()
            Prefs.reset()
            for w in NSApp.windows {
                if let sheet = w.attachedSheet { w.endSheet(sheet) }
            }
            // A stuck modal must not keep the app (and the script waiting on it) alive.
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { exit(failed.isEmpty ? 0 : 1) }
            NSApp.terminate(nil)
        }
    }

    /// Keyboard shortcuts and Quick Look only work in the active app. macOS may refuse to switch
    /// apps while you're typing elsewhere, so ask, then wait for a click on the window.
    private func becomeActive() async {
        var warned = false
        let deadline = Date().addingTimeInterval(90)
        while !NSApp.isActive && Date() < deadline {
            NSRunningApplication.current.activate(options: [.activateAllWindows])
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            try? await Task.sleep(for: .milliseconds(300))
            if !NSApp.isActive && !warned {
                print("WAITING: Sift isn't the active app — click its window to start the tests")
                fflush(stdout)
                warned = true
            }
        }
    }

    private var tests: [(String, () async throws -> Void)] {
        [
            ("F2 renames with the stem selected; undo and redo", renameWithF2),
            ("rename onto an existing name shows an error and changes nothing", renameConflict),
            ("new folder is created, named, and undone", newFolder),
            ("⌘⌫ trashes, selects the next item; ⌘Z restores", trashAndUndo),
            ("⌫ (delete key) trashes; ⌘Z restores", trashWithDeleteKey),
            ("fn⌫ trashes several items; selection moves back at the end", trashSeveral),
            ("⌫ and ⌘⌫ in the search field edit text and do not trash", noTrashWhileTyping),
            ("copy, paste into another folder, paste again asks, Keep Both, undo", copyPaste),
            ("⌥⌘V moves items here; undo moves them back", moveHere),
            ("⌥⌘V into the folder they are already in does nothing", moveIntoSameFolder),
            ("Paste is disabled without files on the clipboard", pasteNeedsFiles),
            ("pasting onto a taken name asks; Return keeps both as “name (2)”; undo", conflictKeepBoth),
            ("Replace sends the old item to the Trash; undo brings it back (copy and move)", conflictReplace),
            ("conflicts: Apply to all + Skip, Esc stops, one by one otherwise", conflictSkipStopApplyAll),
            ("a folder can't be pasted into itself", pasteIntoItself),
            ("copying shows a progress window; clicking Cancel keeps what's done", progressAndCancel),
            ("moving shows progress; closing its window cancels; undo moves back", progressMoveClose),
            ("drag & drop in the details list", dropOnList),
            ("drag & drop on a thumbnail and on the sidebar", dropOnGridAndSidebar),
            ("header ▾ opens the filter popover under its column; title click sorts", headerClicks),
            ("ticking a box in the popover filters; the chip opens and clears it", popoverCheckbox),
            ("header right-click menu: Filter by…, column toggles", headerMenu),
            ("filter box: glob as you type, ↓ into the list, bad regex flagged", searchField),
            ("sidebar: pin, go there, highlight follows, unpin", sidebar),
            ("address bar: relative path, file path, bad path, Esc", addressBar),
            ("history: ⌥↑, ⌘[, ⌘], ⌘↑, ⌥← select where you came from", history),
            ("files changed outside the app show up; selection survives", watcher),
            ("⇧⌘. shows and hides hidden files", hiddenFiles),
            ("⇧⌘R includes subfolders with Folder column and chip", subfolders),
            ("⌘1/⌘2 keep the selection; Esc deselects but keeps filters", viewModes),
            ("thumbnails: → at the end of a row goes to the next row", gridWrap),
            ("Space opens Quick Look, ↓ follows, Space closes", quickLook),
            ("context menu: Show Only / Hide extension", contextMenu),
            ("⌘T opens a tab in the same folder", newTab),
            ("⌘N opens a separate window, not a tab", newWindow),
            ("thumbnails: Shift-click selects a range across rows; ⌘-click adds", gridShiftClick),
            ("⇧⌘F and ⇧⌘P open the filters panel and toggle the preview pane", filtersAndPreview),
            ("no two menu items share a shortcut", uniqueShortcuts),
            ("Trash: ⇧⌘T and the sidebar show it; items there can't be trashed again", trashPlace),
            ("Trash: dropping files on it in the sidebar trashes them", dropOnTrash),
            ("Trash: without access, explains Full Disk Access", trashWithoutAccess),
            ("thumbnails load after scrolling through a big folder", thumbnailsAfterScrolling),
        ]
    }

    // MARK: Fixture

    private static func image(_ color: NSColor, _ type: NSBitmapImageRep.FileType) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 24, pixelsHigh: 16, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        color.setFill()
        NSRect(x: 0, y: 0, width: 24, height: 16).fill()
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: type, properties: [:])!
    }

    /// dest/ Photos/ sub/ a.jpg b.txt c.txt data.json notes.txt photo.png script.py (+ .hidden_config)
    private static func buildFixture(at root: URL) {
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] {
            try? fm.removeItem(at: root.appendingPathComponent(name))
        }
        let files: [(String, Data)] = [
            ("a.jpg", image(.systemRed, .jpeg)),
            ("photo.png", image(.systemBlue, .png)),
            ("b.txt", Data("bee".utf8)),
            ("c.txt", Data("sea".utf8)),
            ("notes.txt", Data("my notes".utf8)),
            ("data.json", Data(#"{"a": 1}"#.utf8)),
            ("script.py", Data("print('hi')".utf8)),
            (".hidden_config", Data("x".utf8)),
            ("Photos/p1.jpg", image(.systemGreen, .jpeg)),
            ("sub/code.swift", Data("let x = 1".utf8)),
            ("sub/deeper/nested.jpg", image(.systemYellow, .jpeg)),
        ]
        try? fm.createDirectory(at: root.appendingPathComponent("dest"), withIntermediateDirectories: true)
        for (path, data) in files {
            let url = root.appendingPathComponent(path)
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url)
        }
    }

    private static let rootListing = ["dest", "Photos", "sub", "a.jpg", "b.txt", "c.txt", "data.json",
                                      "notes.txt", "photo.png", "script.py"]

    /// Back to a fresh fixture, list view, no filters, nothing selected.
    private func reset() async throws {
        for w in NSApp.windows {
            if let sheet = w.attachedSheet { w.endSheet(sheet) }
        }
        TransferJob.delayPerItem = 0
        for transfer in TransferController.active { transfer.cancel(nil) }
        try await waitFor("transfers to stop") { TransferController.active.isEmpty }
        browser.filterPopover?.close()
        if QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible {
            panel.orderOut(nil)
        }
        for w in NSApp.windows where w !== window && w.windowController is BrowserWindowController { w.close() }
        window.makeKeyAndOrderFront(nil)
        await becomeActive()

        Self.buildFixture(at: root)
        for name in (try? FileManager.default.contentsOfDirectory(atPath: trash.path)) ?? [] {
            try? FileManager.default.removeItem(at: trash.appendingPathComponent(name))
        }
        FileOps.pasteboard.clearContents()
        Prefs.pinned = []
        model.keepFiltersOnNavigate = false
        let f = model.filter
        f.clearAll()
        f.showHidden = false
        f.foldersAlwaysVisible = true
        f.patternMode = .glob
        f.caseSensitive = false
        if model.recursive { model.setRecursive(false) }
        model.sort.foldersFirst = true
        browser.setSort(key: .name, ascending: true)
        browser.setViewMode(.list)
        // Let the folder watcher see the rebuild before loading, so it doesn't reload mid-test.
        try await pause(0.45)
        browser.navigate(to: root)
        try await waitLoaded()
        try await waitFor("fresh listing") { self.names() == Self.rootListing }
        window.undoManager?.removeAllActions()
        window.makeFirstResponder(browser.activePane.focusView)
    }

    // MARK: Helpers

    private func check(_ condition: Bool, _ message: @autoclosure () -> String) throws {
        if !condition { throw Failure(description: message()) }
    }

    private func pause(_ seconds: Double) async throws {
        try await Task.sleep(for: .milliseconds(Int(seconds * 1000)))
    }

    private func waitFor(_ what: String, timeout: Double = 3, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                let shown = names().prefix(15).joined(separator: ", ") + (names().count > 15 ? ", … (\(names().count))" : "")
                throw Failure(description: "timed out waiting for \(what) — location \(model.location.lastPathComponent), "
                    + "items [\(shown)], selected [\(selected().joined(separator: ", "))]")
            }
            try await pause(0.025)
        }
    }

    private func waitLoaded() async throws {
        try await pause(0.05)
        try await waitFor("folder to load") { !self.model.isLoading }
        try await pause(0.05)
    }

    /// Presses a key. ⌘/⌃ shortcuts go the way the menu bar handles them (find the item with that
    /// shortcut, validate it, send its action); AppKit's matcher doesn't reliably map synthesized
    /// ⇧-letter and ⌘⌫ events. If the item is disabled, or for plain keys, a key event is posted
    /// to the event queue like a real key press.
    private func press(_ spec: String) async throws {
        // Keys only reach an active app; if focus moved to another app mid-test, wait for it to return.
        if !NSApp.isActive { await becomeActive() }
        let target = NSApp.keyWindow ?? window
        guard let event = Automation.keyEvent(spec, window: target) else { throw Failure(description: "bad key \(spec)") }
        var route = "event"
        if spec.contains("cmd+") || spec.contains("ctrl+") {
            let items = Self.menuItems(NSApp.mainMenu!).filter { Self.shortcut(of: $0) == Self.shortcut(spec) }
            guard items.count == 1, let item = items.first else {
                throw Failure(description: "\(items.count) menu items for \(spec)")
            }
            item.menu?.update()
            if item.isEnabled, let action = item.action {
                route = "menu \(item.title)"
                NSApp.sendAction(action, to: item.target, from: item)
                // A real key press is an event; AppKit closes automatic undo groups after each one.
                NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                                                   timestamp: 0, windowNumber: 0, context: nil, subtype: 0,
                                                   data1: 0, data2: 0)!, atStart: false)
            } else {
                route = "event (\(item.title) disabled)"
                NSApp.postEvent(event, atStart: false)
            }
        } else {
            // Through the event queue, like a real key press (AppKit reads NSApp.currentEvent in places).
            NSApp.postEvent(event, atStart: false)
        }
        if ProcessInfo.processInfo.environment["SIFT_DEBUG_KEYS"] != nil {
            print("KEY \(spec) -> \(route) key=\(NSApp.keyWindow?.className ?? "nil") active=\(NSApp.isActive) "
                + "fr=\(NSApp.keyWindow?.firstResponder?.className ?? "nil")")
        }
        try await pause(0.1)
    }

    private static func menuItems(_ menu: NSMenu) -> [NSMenuItem] {
        menu.items.flatMap { [$0] + ($0.submenu.map(menuItems) ?? []) }
    }

    private static let namedKeys: [String: Int] = [
        "up": NSUpArrowFunctionKey, "down": NSDownArrowFunctionKey, "left": NSLeftArrowFunctionKey,
        "right": NSRightArrowFunctionKey, "f2": NSF2FunctionKey, "backspace": 0x08, "delete": NSDeleteFunctionKey,
        "return": 0x0D, "escape": 0x1B, "space": 0x20, "tab": 0x09,
    ]

    /// A comparable form of a shortcut: "cmd+shift+n" and an item "n"/⇧⌘ give the same string.
    private static func shortcut(_ spec: String) -> String {
        var parts = spec.lowercased().split(separator: "+").map(String.init)
        let name = parts.popLast() ?? ""
        let key = namedKeys[name].map { String(Character(UnicodeScalar($0)!)) } ?? name
        return normalized(key: key, mods: Set(parts.map { $0 == "opt" ? "alt" : $0 }))
    }

    private static func shortcut(of item: NSMenuItem) -> String? {
        guard !item.keyEquivalent.isEmpty else { return nil }
        var mods = Set<String>()
        let m = item.keyEquivalentModifierMask
        if m.contains(.command) { mods.insert("cmd") }
        if m.contains(.shift) { mods.insert("shift") }
        if m.contains(.option) { mods.insert("alt") }
        if m.contains(.control) { mods.insert("ctrl") }
        let key = item.keyEquivalent
        if key != key.lowercased() { mods.insert("shift") } // "N" means ⇧N
        return normalized(key: key == "\u{7F}" ? "\u{8}" : key.lowercased(), mods: mods)
    }

    private static func normalized(key: String, mods: Set<String>) -> String {
        (mods.sorted() + [key]).joined(separator: "+")
    }

    private func url(_ path: String) -> URL { root.appendingPathComponent(path) }
    private func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: url(path).path) }
    private func names() -> [String] { model.visibleItems.map(\.name) }
    private func selected() -> [String] { browser.activePane.selectedItems.map(\.name).sorted() }
    private func listing(_ path: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: url(path).path)) ?? []).sorted()
    }

    private func trashed() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: trash.path)) ?? []).sorted()
    }

    private func select(_ names: String...) {
        let urls = model.visibleItems.filter { names.contains($0.name) }.map(\.url)
        browser.activePane.select(urls: urls, reveal: true)
        browser.selectionChanged()
        window.makeFirstResponder(browser.activePane.focusView)
    }

    /// Opens a folder of the current listing the way a user would: select it, press Return.
    private func enter(_ folder: String) async throws {
        select(folder)
        try await press("return")
        try await waitFor("to enter \(folder)") { self.model.location.lastPathComponent == folder && !self.model.isLoading }
        try await waitLoaded()
    }

    /// The text view editing inside a sheet or the window (field editor).
    private func editor(in w: NSWindow?) -> NSTextView? { w?.firstResponder as? NSTextView }

    private func waitForSheet() async throws -> NSWindow {
        try await waitFor("a sheet") { self.window.attachedSheet != nil }
        try await pause(0.15)
        return window.attachedSheet!
    }

    private func texts(in view: NSView?) -> [String] {
        guard let view else { return [] }
        var out = (view as? NSTextField).map { [$0.stringValue] } ?? []
        for sub in view.subviews { out += texts(in: sub) }
        return out
    }

    private func buttonTitles(in window: NSWindow?) -> [String] {
        func buttons(_ v: NSView) -> [NSButton] { ((v as? NSButton).map { [$0] } ?? []) + v.subviews.flatMap(buttons) }
        return window?.contentView.map(buttons)?.map(\.title) ?? []
    }

    private func clickButton(_ title: String, in sheet: NSWindow?) throws {
        func buttons(_ v: NSView) -> [NSButton] { ((v as? NSButton).map { [$0] } ?? []) + v.subviews.flatMap(buttons) }
        guard let content = sheet?.contentView, let button = buttons(content).first(where: { $0.title == title }) else {
            throw Failure(description: "no \(title) button")
        }
        button.performClick(nil)
    }

    private func replaceText(_ text: String, in tv: NSTextView) {
        tv.selectAll(nil)
        tv.insertText(text, replacementRange: tv.selectedRange())
    }

    /// Clicks at a point of a view: queues mouse-down and mouse-up like real clicks, so tracking
    /// loops see the mouse-up and NSApp.currentEvent is the click while it's handled.
    private func click(_ view: NSView, at point: NSPoint, clickCount: Int = 1,
                       modifiers: NSEvent.ModifierFlags = []) async {
        if !NSApp.isActive { await becomeActive() }
        guard let w = view.window else { return }
        let p = view.convert(point, to: nil)
        func event(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: p, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: clickCount,
                               pressure: type == .leftMouseUp ? 0 : 1)!
        }
        NSApp.postEvent(event(.leftMouseDown), atStart: false)
        NSApp.postEvent(event(.leftMouseUp), atStart: false)
    }

    private func perform(_ item: NSMenuItem?) throws {
        guard let item, let action = item.action else { throw Failure(description: "menu item missing") }
        NSApp.sendAction(action, to: item.target, from: item)
    }

    private func menuItem(_ menu: NSMenu, _ title: String) -> NSMenuItem? {
        for item in menu.items {
            if item.title == title { return item }
            if let sub = item.submenu, let found = menuItem(sub, title) { return found }
        }
        return nil
    }

    private func headerRect(_ column: String) -> NSRect {
        let table = browser.listVC.tableView
        return browser.listVC.headerView.headerRect(ofColumn: table.column(withIdentifier: .init(column)))
    }

    private func clickHeaderChevron(_ column: String) async throws {
        let glyph = FilterHeaderCell.glyphRect(in: headerRect(column))
        await click(browser.listVC.headerView, at: NSPoint(x: glyph.midX, y: glyph.midY))
        try await waitFor("filter popover") { self.browser.isShowingFilterPopover }
        try await pause(0.4)
    }

    // Accessibility walk of the SwiftUI popover content.
    private func axElements(_ root: Any, depth: Int = 0) -> [AnyObject] {
        guard depth < 40 else { return [] }
        let obj = root as AnyObject
        var out = [obj]
        let kids = (obj.accessibilityChildren?() ?? nil) ?? []
        for kid in kids { out += axElements(kid, depth: depth + 1) }
        return out
    }

    private func axDescription(_ obj: AnyObject) -> String {
        let role = (obj.accessibilityRole?() ?? nil)?.rawValue ?? "?"
        let label = (obj.accessibilityLabel?() ?? nil) ?? ""
        let title = (obj.accessibilityTitle?() ?? nil) ?? ""
        return "\(role) '\(label)' '\(title)'"
    }

    private func popoverCheckbox(containing text: String) throws -> AnyObject {
        guard let content = browser.filterPopover?.contentViewController?.view else {
            throw Failure(description: "no popover")
        }
        let all = axElements(content)
        let match = all.first { el in
            guard (el.accessibilityRole?() ?? nil) == .checkBox else { return false }
            let label = ((el.accessibilityLabel?() ?? nil) ?? "") + " " + ((el.accessibilityTitle?() ?? nil) ?? "")
            return label.contains(text)
        }
        guard let match else {
            let summary = all.map(axDescription).filter { !$0.hasPrefix("?") }.prefix(40).joined(separator: "\n        ")
            throw Failure(description: "no checkbox containing \(text) among:\n        \(summary)")
        }
        return match
    }

    // MARK: File operations

    private func renameWithF2() async throws {
        select("notes.txt")
        try await press("f2")
        let sheet = try await waitForSheet()
        try await waitFor("name stem to be selected") { self.editor(in: sheet)?.selectedRange() == NSRange(location: 0, length: 5) }
        let tv = editor(in: sheet)!
        tv.insertText("renamed", replacementRange: tv.selectedRange())
        try await press("return")
        try await waitFor("renamed.txt on disk") { self.exists("renamed.txt") && !self.exists("notes.txt") }
        try await waitFor("renamed file selected") { self.selected() == ["renamed.txt"] }
        try check(window.attachedSheet == nil, "sheet still open")
        try await press("cmd+z")
        try await waitFor("undo of rename") { self.exists("notes.txt") && !self.exists("renamed.txt") }
        try await waitFor("list to show notes.txt again") { self.names().contains("notes.txt") }
        try await press("cmd+shift+z")
        try await waitFor("redo of rename") { self.exists("renamed.txt") && !self.exists("notes.txt") }
    }

    private func renameConflict() async throws {
        select("notes.txt")
        try await press("f2")
        let sheet = try await waitForSheet()
        replaceText("data.json", in: editor(in: sheet)!)
        try await press("return")
        try await waitFor("error sheet") {
            self.window.attachedSheet.map { $0 !== sheet } ?? false
        }
        let message = texts(in: window.attachedSheet?.contentView).joined(separator: " ")
        try check(message.localizedCaseInsensitiveContains("already"), "error says: \(message)")
        try clickButton("OK", in: window.attachedSheet)
        try await waitFor("error dismissed") { self.window.attachedSheet == nil }
        try check(exists("notes.txt"), "notes.txt is gone")
        try check((try? String(contentsOf: url("data.json"), encoding: .utf8)) == #"{"a": 1}"#, "data.json was replaced")
        try check(window.undoManager?.canUndo != true, "a failed rename left an undo step")
    }

    private func newFolder() async throws {
        try await press("cmd+shift+n")
        try await waitFor("New Folder on disk") { self.exists("New Folder") }
        let sheet = try await waitForSheet()
        try await waitFor("whole folder name selected") {
            self.editor(in: sheet)?.selectedRange() == NSRange(location: 0, length: 10)
        }
        let tv = editor(in: sheet)!
        tv.insertText("Made", replacementRange: tv.selectedRange())
        try await press("return")
        try await waitFor("folder renamed") { self.exists("Made") && !self.exists("New Folder") }
        try await waitFor("new folder selected") { self.selected() == ["Made"] }
        try await press("cmd+z")
        try await waitFor("undo of rename") { self.exists("New Folder") && !self.exists("Made") }
        try await press("cmd+z")
        try await waitFor("undo of create") { !self.exists("New Folder") }
        try check(trashed() == ["New Folder"], "trash holds \(trashed())")
        try await waitFor("list without the folder") { self.names() == Self.rootListing }
    }

    private func trashAndUndo() async throws {
        select("c.txt")
        try await press("cmd+backspace")
        try await waitFor("c.txt trashed") { !self.exists("c.txt") }
        try check(trashed() == ["c.txt"], "trash holds \(trashed())")
        try await waitFor("next item selected") { self.selected() == ["data.json"] }
        try await press("cmd+z")
        try await waitFor("c.txt restored") { self.exists("c.txt") }
        try await waitFor("list shows c.txt") { self.names() == Self.rootListing }
        try check(trashed().isEmpty, "trash still holds \(trashed())")
    }

    private func trashWithDeleteKey() async throws {
        select("b.txt")
        try await press("backspace")
        try await waitFor("b.txt trashed") { !self.exists("b.txt") }
        try check(model.location == root.standardizedFileURL, "⌫ navigated to \(model.location.path)")
        try await waitFor("next item selected") { self.selected() == ["c.txt"] }
        try await press("backspace")
        try await waitFor("c.txt trashed too") { !self.exists("c.txt") }
        try check(trashed() == ["b.txt", "c.txt"], "trash holds \(trashed())")
        try await press("cmd+z")
        try await waitFor("c.txt restored") { self.exists("c.txt") }
        try await press("cmd+z")
        try await waitFor("b.txt restored") { self.exists("b.txt") }
        select()
        try await press("backspace")
        try await pause(0.3)
        try check(trashed().isEmpty && model.location == root.standardizedFileURL, "⌫ with nothing selected did something")
        select("b.txt")
        let item = menuItem(browser.contextMenu(), "Move to Trash")
        try check(item?.keyEquivalent == "\u{8}" && item?.keyEquivalentModifierMask == [], "context menu doesn't show ⌫")
    }

    private func trashSeveral() async throws {
        select("photo.png", "script.py")
        try await press("delete")
        try await waitFor("both trashed") { !self.exists("photo.png") && !self.exists("script.py") }
        try await waitFor("previous item selected") { self.selected() == ["notes.txt"] }
        try await press("cmd+z")
        try await waitFor("both restored by one undo") { self.exists("photo.png") && self.exists("script.py") }
    }

    private func noTrashWhileTyping() async throws {
        select("b.txt")
        try await press("cmd+f")
        try check(editor(in: window) != nil, "search field not focused")
        editor(in: window)!.insertText("abc", replacementRange: NSRange(location: 0, length: 0))
        try await press("cmd+backspace")
        editor(in: window)!.insertText("xyz", replacementRange: NSRange(location: 0, length: 0))
        try await press("backspace")
        try await pause(0.4)
        try check(editor(in: window)?.string == "xy", "⌫ didn't edit the text: \(editor(in: window)?.string ?? "-")")
        try check(exists("b.txt"), "b.txt was trashed while typing")
        try check(trashed().isEmpty, "something was trashed: \(trashed())")
    }

    private func copyPaste() async throws {
        select("data.json")
        try await press("cmd+c")
        try check(FileOps.fileURLs(from: FileOps.pasteboard) == [url("data.json")], "clipboard holds the file")
        try await enter("sub")
        try await press("cmd+v")
        try await waitFor("pasted copy") { self.exists("sub/data.json") }
        try await waitFor("pasted file selected") { self.selected() == ["data.json"] }
        try await press("cmd+v")
        try clickButton("Keep Both", in: try await conflictSheet("data.json"))
        try await waitFor("second paste gets a numbered name") { self.exists("sub/data (2).json") }
        try await waitFor("second copy selected") { self.selected() == ["data (2).json"] }
        try await press("cmd+z")
        try await waitFor("undo removes the copy") { !self.exists("sub/data (2).json") }
        try check(exists("sub/data.json") && exists("data.json"),
                  "other files touched: sub \(listing("sub")) root has data.json \(exists("data.json")) trash \(trashed())")
        try check(trashed() == ["data (2).json"], "trash holds \(trashed())")
    }

    private func moveHere() async throws {
        select("script.py", "b.txt")
        try await press("cmd+c")
        try await enter("dest")
        try await press("cmd+alt+v")
        try await waitFor("files moved") {
            self.exists("dest/script.py") && self.exists("dest/b.txt") && !self.exists("script.py") && !self.exists("b.txt")
        }
        try await waitFor("moved files selected") { self.selected() == ["b.txt", "script.py"] }
        try await press("cmd+z")
        try await waitFor("undo moves them back") {
            self.exists("script.py") && self.exists("b.txt") && !self.exists("dest/b.txt")
        }
        try check(trashed().isEmpty, "undoing a move must not trash anything")
    }

    private func moveIntoSameFolder() async throws {
        select("a.jpg")
        try await press("cmd+c")
        try await press("cmd+alt+v")
        try await pause(0.6)
        try check(names() == Self.rootListing, "listing changed: \(names())")
        try await press("cmd+v")
        try await waitFor("paste duplicates in place") { self.exists("a copy.jpg") }
    }

    private func pasteNeedsFiles() async throws {
        FileOps.pasteboard.clearContents()
        FileOps.pasteboard.setString("just text", forType: .string)
        let paste = menuItem(NSApp.mainMenu!, "Paste")
        try check(paste != nil && !browser.validateMenuItem(paste!), "Paste enabled for text")
        try await press("cmd+v")
        try await pause(0.4)
        try check(names() == Self.rootListing, "listing changed: \(names())")
        select("b.txt")
        try await press("cmd+c")
        try check(browser.validateMenuItem(paste!), "Paste disabled after copying a file")
    }

    // MARK: Copy / move: conflicts and progress

    private func write(_ path: String, _ text: String) throws { try Data(text.utf8).write(to: url(path)) }
    private func text(_ path: String) -> String? { try? String(contentsOf: url(path), encoding: .utf8) }
    private var progressWindowShown: Bool {
        NSApp.windows.contains { $0 is NSPanel && ["Copying", "Moving"].contains($0.title) && $0.isVisible }
    }

    /// With SIFT_SNAPSHOTS=DIR, saves what a window shows as DIR/name.png, to look at the layout.
    private func snapshot(_ w: NSWindow?, _ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["SIFT_SNAPSHOTS"], let view = w?.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
    }

    /// Waits for the conflict sheet about `name` (the next one opens after the last one closes).
    private func conflictSheet(_ name: String) async throws -> NSWindow {
        try await waitFor("conflict sheet for \(name)") {
            guard let sheet = self.window.attachedSheet else { return false }
            return self.texts(in: sheet.contentView).joined(separator: " ").contains("“\(name)” already exists")
        }
        try await pause(0.15)
        return window.attachedSheet!
    }

    private func copyToClipboard(_ names: String...) {
        FileOps.pasteboard.clearContents()
        FileOps.pasteboard.writeObjects(names.map { url($0) as NSURL })
    }

    private func conflictKeepBoth() async throws {
        try write("dest/b.txt", "old bee")
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-86_400)],
                                              ofItemAtPath: url("dest/b.txt").path)
        select("b.txt")
        try await press("cmd+c")
        try await enter("dest")
        try await press("cmd+v")
        let sheet = try await conflictSheet("b.txt")
        let shown = texts(in: sheet.contentView).joined(separator: " ")
        try check(shown.contains("already exists in “dest”") && shown.contains("In “dest”: 7 bytes · ")
                  && shown.contains("Copying: 3 bytes · ") && shown.contains("· newer"), "sheet text: \(shown)")
        snapshot(sheet, "conflict")
        let buttons = buttonTitles(in: sheet)
        try check(["Keep Both", "Replace", "Skip", "Stop"].allSatisfy(buttons.contains), "buttons: \(buttons)")
        try check(!buttons.contains { $0.hasPrefix("Apply to all") }, "Apply to all offered for a single conflict")
        try await press("return") // the default button
        try await waitFor("numbered copy") { self.exists("dest/b (2).txt") }
        try await waitFor("copy selected") { self.selected() == ["b (2).txt"] }
        try check(text("dest/b.txt") == "old bee" && text("dest/b (2).txt") == "bee", "contents mixed up")
        try check(!progressWindowShown, "a progress window flashed up for a tiny copy")
        try await press("cmd+z")
        try await waitFor("undo removes the copy") { !self.exists("dest/b (2).txt") }
        try check(text("dest/b.txt") == "old bee" && listing("dest") == ["b.txt"], "dest: \(listing("dest"))")
    }

    private func conflictReplace() async throws {
        try write("dest/b.txt", "old bee")
        try write("dest/c.txt", "old sea")
        select("b.txt")
        try await press("cmd+c")
        try await enter("dest")
        try await press("cmd+v")
        try clickButton("Replace", in: try await conflictSheet("b.txt"))
        try await waitFor("replaced") { self.text("dest/b.txt") == "bee" }
        try check(exists("b.txt"), "copying removed the original")
        try check(trashed() == ["b.txt"] && (try? String(contentsOf: trash.appendingPathComponent("b.txt"), encoding: .utf8)) == "old bee",
                  "old item not in the Trash: \(trashed())")
        try await press("cmd+z")
        try await waitFor("undo restores the old item") { self.text("dest/b.txt") == "old bee" }
        try check(listing("dest") == ["b.txt", "c.txt"], "dest after undo: \(listing("dest"))")

        copyToClipboard("c.txt")
        try await press("cmd+alt+v")
        let sheet = try await conflictSheet("c.txt")
        try check(texts(in: sheet.contentView).joined(separator: " ").contains("Moving: 3 bytes"), "move sheet text")
        try clickButton("Replace", in: sheet)
        try await waitFor("moved over the old one") { self.text("dest/c.txt") == "sea" && !self.exists("c.txt") }
        try await press("cmd+z")
        try await waitFor("undo moves it back and restores the old one") {
            self.text("c.txt") == "sea" && self.text("dest/c.txt") == "old sea"
        }
    }

    private func conflictSkipStopApplyAll() async throws {
        try write("dest/b.txt", "old bee")
        try write("dest/c.txt", "old sea")
        select("b.txt", "c.txt", "notes.txt")
        try await press("cmd+c")
        try await enter("dest")
        try await press("cmd+v")
        var sheet = try await conflictSheet("b.txt")
        try clickButton("Apply to all 2 conflicts", in: sheet)
        try clickButton("Skip", in: sheet)
        try await waitFor("the free name is copied") { self.exists("dest/notes.txt") }
        try check(listing("dest") == ["b.txt", "c.txt", "notes.txt"] && text("dest/b.txt") == "old bee"
                  && text("dest/c.txt") == "old sea", "dest: \(listing("dest"))")
        try check(window.attachedSheet == nil, "asked again after Apply to all")

        // Now all three are taken. Esc (Stop) on the first question cancels everything.
        try await press("cmd+v")
        sheet = try await conflictSheet("b.txt")
        snapshot(sheet, "conflict-apply-all")
        try check(buttonTitles(in: sheet).contains("Apply to all 3 conflicts"), "buttons: \(buttonTitles(in: sheet))")
        try await press("escape")
        try await waitFor("sheet closed") { self.window.attachedSheet == nil }
        try await pause(0.5)
        try check(listing("dest") == ["b.txt", "c.txt", "notes.txt"], "Stop changed dest: \(listing("dest"))")

        // One question per item otherwise.
        try await press("cmd+v")
        try clickButton("Skip", in: try await conflictSheet("b.txt"))
        try clickButton("Keep Both", in: try await conflictSheet("c.txt"))
        try clickButton("Replace", in: try await conflictSheet("notes.txt"))
        try await waitFor("c kept twice") { self.exists("dest/c (2).txt") }
        try await waitFor("notes replaced") { self.trashed() == ["notes.txt"] }
        try check(listing("dest") == ["b.txt", "c (2).txt", "c.txt", "notes.txt"], "dest: \(listing("dest"))")
    }

    private func pasteIntoItself() async throws {
        select("sub")
        try await press("cmd+c")
        try await enter("sub")
        try await press("cmd+v")
        let sheet = try await waitForSheet()
        let message = texts(in: sheet.contentView).joined(separator: " ")
        try check(message.contains("“sub” can’t be copied into itself."), "message: \(message)")
        try clickButton("OK", in: sheet)
        try await waitFor("error dismissed") { self.window.attachedSheet == nil }
        try check(listing("sub") == ["code.swift", "deeper"], "sub changed: \(listing("sub"))")
    }

    private func progressAndCancel() async throws {
        TransferJob.delayPerItem = 0.5
        defer { TransferJob.delayPerItem = 0 }
        select("a.jpg", "b.txt", "c.txt", "data.json", "notes.txt")
        try await press("cmd+c")
        try await enter("dest")
        try await press("cmd+v")
        try await waitFor("progress window") { TransferController.active.first?.panel?.isVisible == true }
        let transfer = TransferController.active[0]
        try check(transfer.panel?.title == "Copying", "title \(transfer.panel?.title ?? "")")
        try check(transfer.heading.stringValue == "Copying 5 items to “dest”", "heading: \(transfer.heading.stringValue)")
        try check(transfer.detail.stringValue == "from “fixture”", "detail: \(transfer.detail.stringValue)")
        try check(NSApp.keyWindow === window, "the progress window took keyboard focus")
        try await waitFor("an item done") { transfer.countLabel.stringValue.hasPrefix("1 of 5 items done") }
        try check(transfer.countLabel.stringValue.contains(" of ") && transfer.bar.doubleValue > 0,
                  "count: \(transfer.countLabel.stringValue) bar: \(transfer.bar.doubleValue)")
        try check(["b.txt", "c.txt"].contains(transfer.itemLabel.stringValue), "item: \(transfer.itemLabel.stringValue)")
        snapshot(transfer.panel, "progress-copy")

        let cancel = transfer.cancelButton
        await click(cancel, at: NSPoint(x: cancel.bounds.midX, y: cancel.bounds.midY))
        try await waitFor("transfer stopped") { TransferController.active.isEmpty }
        try check(!progressWindowShown, "progress window still open")
        let copied = listing("dest")
        try check((1...2).contains(copied.count) && copied.allSatisfy { ["a.jpg", "b.txt"].contains($0) },
                  "copied before Cancel: \(copied)")
        try await waitFor("what was copied is selected") { self.selected() == copied }
        try check(window.attachedSheet == nil, "Cancel showed an error")
        try await press("cmd+z")
        try await waitFor("undo removes the copies") { self.listing("dest").isEmpty }
    }

    private func progressMoveClose() async throws {
        TransferJob.delayPerItem = 0.5
        defer { TransferJob.delayPerItem = 0 }
        let names = ["a.jpg", "b.txt", "c.txt"]
        copyToClipboard("a.jpg", "b.txt", "c.txt")
        try await enter("dest")
        try await press("cmd+alt+v")
        try await waitFor("progress window") { TransferController.active.first?.panel?.isVisible == true }
        let transfer = TransferController.active[0]
        try check(transfer.panel?.title == "Moving" && transfer.heading.stringValue == "Moving 3 items to “dest”",
                  "heading: \(transfer.heading.stringValue)")
        try await waitFor("an item moved") { !self.listing("dest").isEmpty }
        transfer.panel?.standardWindowButton(.closeButton)?.performClick(nil)
        try await waitFor("transfer stopped") { TransferController.active.isEmpty }
        let moved = listing("dest")
        try check((1...2).contains(moved.count), "moved before closing: \(moved)")
        for name in names {
            try check(exists(name) != exists("dest/\(name)"), "\(name) is in both places or neither")
        }
        try await press("cmd+z")
        try await waitFor("undo moves them back") { self.listing("dest").isEmpty && names.allSatisfy { self.exists($0) } }
    }

    // MARK: Drag & drop

    private func dropOnList() async throws {
        let list = browser.listVC
        let table = list.tableView
        func row(_ name: String) -> Int { list.items.firstIndex { $0.name == name } ?? -1 }

        // Plain drag of a file onto a folder row: move.
        var drag = FakeDrag(urls: [url("a.jpg")], mask: [.copy, .move, .generic], window: window)
        try check(list.tableView(table, validateDrop: drag, proposedRow: row("Photos"), proposedDropOperation: .on) == .move,
                  "plain drag onto a folder should move")
        try check(list.tableView(table, acceptDrop: drag, row: row("Photos"), dropOperation: .on), "drop refused")
        try await waitFor("moved into Photos") { self.exists("Photos/a.jpg") && !self.exists("a.jpg") }
        try await press("cmd+z")
        try await waitFor("undo of drop") { self.exists("a.jpg") && !self.exists("Photos/a.jpg") }

        // ⌥-drag (source only allows copy): copy.
        drag = FakeDrag(urls: [url("b.txt")], mask: [.copy], window: window)
        try check(list.tableView(table, validateDrop: drag, proposedRow: row("dest"), proposedDropOperation: .on) == .copy,
                  "⌥-drag should copy")
        _ = list.tableView(table, acceptDrop: drag, row: row("dest"), dropOperation: .on)
        try await waitFor("copied into dest") { self.exists("dest/b.txt") && self.exists("b.txt") }

        // A folder can't go into itself.
        drag = FakeDrag(urls: [url("Photos")], mask: [.copy, .move, .generic], window: window)
        try check(list.tableView(table, validateDrop: drag, proposedRow: row("Photos"), proposedDropOperation: .on) == [],
                  "folder into itself should be refused")

        // Dropping a file from elsewhere onto a file row lands in the current folder, and selects it.
        drag = FakeDrag(urls: [url("Photos/p1.jpg")], mask: [.copy, .move, .generic], window: window)
        try check(list.tableView(table, validateDrop: drag, proposedRow: row("b.txt"), proposedDropOperation: .on) == .move,
                  "drop on a file row should target this folder")
        _ = list.tableView(table, acceptDrop: drag, row: -1, dropOperation: .on)
        try await waitFor("moved here") { self.exists("p1.jpg") && !self.exists("Photos/p1.jpg") }
        try await waitFor("dropped file selected") { self.selected() == ["p1.jpg"] }

        // Dragging files onto the folder they're already in does nothing.
        drag = FakeDrag(urls: [url("c.txt")], mask: [.copy, .move, .generic], window: window)
        try check(list.tableView(table, validateDrop: drag, proposedRow: row("c.txt"), proposedDropOperation: .above) == [],
                  "drop into own folder should be refused")
    }

    private func dropOnGridAndSidebar() async throws {
        browser.setViewMode(.grid)
        try await pause(0.3)
        let grid = browser.gridVC
        let cv = grid.collectionView
        let destIndex = grid.items.firstIndex { $0.name == "dest" }!
        let drag = FakeDrag(urls: [url("c.txt")], mask: [.copy, .move, .generic], window: window)
        var proposed = NSIndexPath(forItem: destIndex, inSection: 0)
        var operation = NSCollectionView.DropOperation.on
        let op = grid.collectionView(cv, validateDrop: drag, proposedIndexPath: &proposed, dropOperation: &operation)
        try check(op == .move, "grid drop onto folder: \(op)")
        _ = grid.collectionView(cv, acceptDrop: drag, indexPath: IndexPath(item: destIndex, section: 0), dropOperation: .on)
        try await waitFor("moved into dest") { self.exists("dest/c.txt") && !self.exists("c.txt") }

        Prefs.pinned = [url("sub")]
        let sidebar = browser.sidebarVC
        try await waitFor("pinned row") { sidebar.rows.indices.contains { sidebar.place(at: $0)?.section == .pinned } }
        let pinRow = sidebar.rows.indices.first { sidebar.place(at: $0)?.section == .pinned }!
        let drag2 = FakeDrag(urls: [url("data.json")], mask: [.copy, .move, .generic], window: window)
        let op2 = sidebar.tableView(sidebar.tableView, validateDrop: drag2, proposedRow: pinRow, proposedDropOperation: .on)
        try check(op2 == .move, "sidebar drop: \(op2)")
        _ = sidebar.tableView(sidebar.tableView, acceptDrop: drag2, row: pinRow, dropOperation: .on)
        try await waitFor("moved into pinned folder") { self.exists("sub/data.json") && !self.exists("data.json") }
        try check(model.location == root.standardizedFileURL, "dropping on the sidebar navigated away")
    }

    // MARK: Header and popovers

    private func headerClicks() async throws {
        let header = browser.listVC.headerView
        try await clickHeaderChevron("ext")
        try check(model.sort.key == .name, "the ▾ also sorted (\(model.sort.key))")
        _ = try popoverCheckbox(containing: ".png") // it's the Extension panel

        let col = headerRect("ext")
        let colOnScreen = window.convertToScreen(header.convert(col, to: nil))
        let pop = browser.filterPopover!.contentViewController!.view.window!.frame
        try check(pop.maxY <= colOnScreen.minY + 2 && pop.maxY >= colOnScreen.minY - 30,
                  "popover top \(pop.maxY) not just under the header bottom \(colOnScreen.minY)")
        try check(pop.minX < colOnScreen.midX && pop.maxX > colOnScreen.midX,
                  "popover \(pop) doesn't sit under the column \(colOnScreen)")
        browser.filterPopover?.close()
        try await waitFor("popover closed") { !self.browser.isShowingFilterPopover }

        let size = headerRect("size")
        await click(header, at: NSPoint(x: size.minX + 12, y: size.midY))
        try await waitFor("sort by size") { self.model.sort.key == .size }
        try check(!browser.isShowingFilterPopover, "title click opened the filter")
        let ascending = model.sort.ascending
        try await pause(0.3)
        await click(header, at: NSPoint(x: size.minX + 12, y: size.midY))
        try await waitFor("sort direction flips") { self.model.sort.ascending != ascending }
        let files = model.visibleItems.filter { !$0.isDirectory }.compactMap(\.size)
        try check(files == files.sorted(by: model.sort.ascending ? (<) : (>)), "not sorted by size: \(files)")
        try check(Array(names().prefix(3)) == ["dest", "Photos", "sub"], "folders not first: \(names())")
    }

    private func popoverCheckbox() async throws {
        try await clickHeaderChevron("ext")
        let png = try popoverCheckbox(containing: ".png")
        _ = png.accessibilityPerformPress?()
        try await waitFor("png filter") { self.model.filter.extensions == ["png"] }
        try await waitFor("list filtered") { self.names() == ["dest", "Photos", "sub", "photo.png"] }
        let extCell = browser.listVC.tableView.tableColumn(withIdentifier: .init("ext"))?.headerCell as? FilterHeaderCell
        try check(extCell?.filterActive == true, "Extension header doesn't show the filter")
        let txt = try popoverCheckbox(containing: ".txt")
        _ = txt.accessibilityPerformPress?()
        try await waitFor("png + txt") { self.model.filter.extensions == ["png", "txt"] }
        browser.filterPopover?.close()
        try await waitFor("popover closed") { !self.browser.isShowingFilterPopover }

        let chips = browser.filterBar.chips.arrangedSubviews.compactMap { $0 as? ChipView }
        try check(chips.count == 1, "\(chips.count) chips")
        let buttons = chips[0].subviews.flatMap(\.subviews).compactMap { $0 as? ClosureButton }
        let open = buttons.first { $0.toolTip != "Remove this filter" }
        let clear = buttons.first { $0.toolTip == "Remove this filter" }
        try check(open?.title.contains("png") == true, "chip title \(open?.title ?? "-")")
        open?.performClick(nil)
        try await waitFor("chip opens its filter") { self.browser.isShowingFilterPopover }
        browser.filterPopover?.close()
        clear?.performClick(nil)
        try await waitFor("chip × clears the filter") { self.model.filter.extensions.isEmpty }
        try await waitFor("full listing") { self.names() == Self.rootListing }
        try check(browser.filterBar.chips.arrangedSubviews.isEmpty, "chip still shown")
        try check(extCell?.filterActive == false, "header still shows a filter")
    }

    private func headerMenu() async throws {
        let header = browser.listVC.headerView
        let rect = headerRect("size")
        let p = header.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        let event = NSEvent.mouseEvent(with: .rightMouseDown, location: p, modifierFlags: [], timestamp: 0,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                       clickCount: 1, pressure: 1)!
        guard let menu = header.menu(for: event) else { throw Failure(description: "no header menu") }
        try check(menu.items.first?.title == "Filter by Size…", "first item \(menu.items.first?.title ?? "-")")
        let created = menuItem(menu, "Date Created")
        try check(created?.state == .off, "Date Created should start hidden")
        try perform(created)
        let column = browser.listVC.tableView.tableColumn(withIdentifier: .init("created"))!
        try check(!column.isHidden, "Date Created not shown")
        try perform(menuItem(menu, "Filter by Size…"))
        try await waitFor("size popover") { self.browser.isShowingFilterPopover }
        browser.filterPopover?.close()
        try perform(menuItem(header.menu(for: event)!, "Date Created"))
        try check(column.isHidden, "Date Created not hidden again")
    }

    private func searchField() async throws {
        try await press("cmd+f")
        guard let tv = editor(in: window), tv.delegate === browser.navBar.search else {
            throw Failure(description: "⌘F didn't focus the filter box")
        }
        tv.insertText("*.txt", replacementRange: tv.selectedRange())
        try await waitFor("pattern applied") { self.model.filter.pattern == "*.txt" }
        try await waitFor("only txt files") { self.names() == ["dest", "Photos", "sub", "b.txt", "c.txt", "notes.txt"] }
        try check(browser.filterBar.countLabel.stringValue == "6 of 10", "count label \(browser.filterBar.countLabel.stringValue)")
        try await press("down")
        try check(window.firstResponder === browser.listVC.tableView, "↓ didn't move into the list")
        try check(selected() == ["dest"], "first item not selected: \(selected())")

        let mode = browser.navBar.modeControl
        mode.selectedSegment = PatternMode.allCases.firstIndex(of: .regex)!
        NSApp.sendAction(mode.action!, to: mode.target, from: mode)
        try await waitFor("regex mode") { self.model.filter.patternMode == .regex }
        try await pause(0.1)
        try check(browser.navBar.search.textColor == .systemRed, "bad regex not shown in red")
        try check(browser.statusBar.left.stringValue.contains("⚠︎"), "status: \(browser.statusBar.left.stringValue)")
        try check(names().count == 10, "bad regex should show everything, got \(names().count)")
        try await press("cmd+alt+k")
        try await waitFor("Clear All Filters empties the filter box") { self.browser.navBar.search.stringValue.isEmpty }
    }

    // MARK: Navigation

    private func sidebar() async throws {
        let sidebar = browser.sidebarVC
        select("sub")
        try await press("cmd+ctrl+t")
        try await waitFor("pinned") { Prefs.pinned.map(\.standardizedFileURL) == [self.url("sub").standardizedFileURL] }
        func pinnedRow() -> Int? { sidebar.rows.indices.first { sidebar.place(at: $0)?.section == .pinned } }
        try await waitFor("sidebar row") { pinnedRow() != nil }
        sidebar.tableView.selectRowIndexes([pinnedRow()!], byExtendingSelection: false)
        try await waitFor("went to sub") { self.model.location.lastPathComponent == "sub" }
        try await press("cmd+[")
        try await waitFor("back at the fixture") { self.model.location == self.root.standardizedFileURL }
        try check(sidebar.tableView.selectedRow == -1, "sidebar still highlights row \(sidebar.tableView.selectedRow)")
        try await enter("sub")
        try check(sidebar.tableView.selectedRow == pinnedRow(), "sidebar doesn't highlight the pinned folder")

        let menu = NSMenu()
        sidebar.fill(menu, forRow: pinnedRow()!)
        try check(menu.items.map(\.title).contains("Open in New Tab"), "menu: \(menu.items.map(\.title))")
        try perform(menuItem(menu, "Remove from Sidebar"))
        try await waitFor("unpinned") { pinnedRow() == nil && Prefs.pinned.isEmpty }
    }

    private func addressBar() async throws {
        let bar = browser.navBar.address
        try await press("cmd+l")
        guard let tv = editor(in: window), !bar.field.isHidden else { throw Failure(description: "⌘L didn't start editing") }
        try check(tv.string == (root.path as NSString).abbreviatingWithTildeInPath, "address shows \(tv.string)")
        replaceText("sub/deeper", in: tv)
        try await press("return")
        try await waitFor("relative path") { self.model.location.path.hasSuffix("fixture/sub/deeper") }
        try check(bar.field.isHidden, "address field still showing")
        try check(window.firstResponder === browser.listVC.tableView, "focus not back in the list")

        try await press("cmd+l")
        replaceText(url("sub/code.swift").path, in: editor(in: window)!)
        try await press("return")
        try await waitFor("file path opens its folder") { self.model.location.lastPathComponent == "sub" && !self.model.isLoading }
        try await waitFor("and selects the file") { self.selected() == ["code.swift"] }

        try await press("cmd+l")
        replaceText("/no/such/place", in: editor(in: window)!)
        try await press("return")
        try await pause(0.3)
        try check(model.location.lastPathComponent == "sub", "bad path navigated to \(model.location.path)")
        try check(browser.statusBar.left.stringValue.contains("No such folder"), "status: \(browser.statusBar.left.stringValue)")

        try await press("cmd+l")
        replaceText("/tmp", in: editor(in: window)!)
        try await press("escape")
        try await pause(0.3)
        try check(bar.field.isHidden, "Esc didn't end editing")
        try check(model.location.lastPathComponent == "sub", "Esc navigated")
    }

    private func history() async throws {
        try await enter("Photos")
        try check(browser.navBar.back.isEnabled, "Back disabled")
        try await press("alt+up")
        try await waitFor("⌥↑ goes up") { self.model.location == self.root.standardizedFileURL }
        try await waitFor("and selects Photos") { self.selected() == ["Photos"] }
        try await press("cmd+[")
        try await waitFor("⌘[ back to Photos") { self.model.location.lastPathComponent == "Photos" }
        try await press("cmd+]")
        try await waitFor("⌘] forward") { self.model.location == self.root.standardizedFileURL }
        try await waitFor("selects Photos again") { self.selected() == ["Photos"] }
        try check(!browser.navBar.forward.isEnabled, "Forward still enabled")
        try await press("cmd+up")
        try await waitFor("⌘↑ up") { self.model.location == self.root.deletingLastPathComponent().standardizedFileURL }
        try await waitFor("selects the fixture folder") { self.selected() == ["fixture"] }
        try await press("alt+left")
        try await waitFor("⌥← back") { self.model.location == self.root.standardizedFileURL }
        try check(window.title == "fixture", "window title \(window.title)")
    }

    private func watcher() async throws {
        select("b.txt")
        try Data("new".utf8).write(to: url("made-outside.txt"))
        try await waitFor("new file appears", timeout: 4) { self.names().contains("made-outside.txt") }
        try check(selected() == ["b.txt"], "selection lost: \(selected())")
        try FileManager.default.removeItem(at: url("c.txt"))
        try await waitFor("deleted file disappears", timeout: 4) { !self.names().contains("c.txt") }
        try check(selected() == ["b.txt"], "selection lost: \(selected())")
    }

    private func hiddenFiles() async throws {
        try await press("cmd+shift+.")
        try await waitFor("hidden file shown") { self.names().contains(".hidden_config") }
        try await press("cmd+shift+.")
        try await waitFor("hidden file hidden") { !self.names().contains(".hidden_config") }
    }

    private func subfolders() async throws {
        try await press("cmd+shift+r")
        try await waitFor("recursive listing") { self.model.recursive && !self.model.isLoading && self.names().contains("nested.jpg") }
        let folderColumn = browser.listVC.tableView.tableColumn(withIdentifier: .init("folder"))!
        try check(!folderColumn.isHidden, "Folder column hidden")
        let chips = browser.filterBar.chips.arrangedSubviews.compactMap { $0 as? ChipView }
        let chipTitles = chips.flatMap(\.subviews).flatMap(\.subviews).compactMap { ($0 as? NSButton)?.title }
        try check(chipTitles.contains("Including subfolders"), "chips: \(chipTitles)")
        let nested = model.visibleItems.first { $0.name == "nested.jpg" }
        try check(nested?.relativeDir == "sub/deeper", "nested.jpg folder \(nested?.relativeDir ?? "-")")
        try await press("cmd+shift+r")
        try await waitFor("flat again") { !self.model.recursive && self.names() == Self.rootListing }
        try check(folderColumn.isHidden, "Folder column still shown")
    }

    private func viewModes() async throws {
        model.filter.extensions = ["txt", "json"]
        try await waitFor("filtered") { self.names().count == 7 }
        select("b.txt", "data.json")
        try await press("cmd+1")
        try check(browser.viewMode == .grid, "not in thumbnails")
        try check(selected() == ["b.txt", "data.json"], "grid selection \(selected())")
        try check(window.firstResponder === browser.gridVC.collectionView, "grid not focused")
        try await press("cmd+2")
        try check(browser.viewMode == .list && selected() == ["b.txt", "data.json"], "list selection \(selected())")
        try await press("escape")
        try check(selected().isEmpty, "Esc didn't deselect")
        try check(model.filter.extensions == ["txt", "json"], "Esc cleared filters")
    }

    private func gridWrap() async throws {
        try await press("cmd+1")
        try await pause(0.3)
        let grid = browser.gridVC
        let columns = grid.columnsCount()
        try check(columns >= 2 && columns < 10, "\(columns) columns")
        let endOfRow = model.visibleItems[columns - 1].name
        select(endOfRow)
        try await press("right")
        try check(selected() == [model.visibleItems[columns].name], "→ from \(endOfRow) went to \(selected())")
        try await press("left")
        try check(selected() == [endOfRow], "← didn't come back: \(selected())")
        select("dest")
        try await press("return")
        try await waitFor("Return opens the folder") { self.model.location.lastPathComponent == "dest" }
    }

    private func quickLook() async throws {
        select("a.jpg")
        try await press("space")
        let panel = QLPreviewPanel.shared()!
        try await waitFor("Quick Look") { panel.isVisible }
        try await pause(0.5)
        try check(panel.currentPreviewItem?.previewItemURL?.lastPathComponent == "a.jpg", "showing \(String(describing: panel.currentPreviewItem?.previewItemURL))")
        try await press("down")
        try await waitFor("↓ moves the selection") { self.selected() == ["b.txt"] }
        try await waitFor("and the preview") { panel.currentPreviewItem?.previewItemURL?.lastPathComponent == "b.txt" }
        try await press("space")
        try await waitFor("Space closes it") { !panel.isVisible }
    }

    private func contextMenu() async throws {
        select("b.txt")
        var menu = browser.contextMenu()
        try perform(menuItem(menu, "Show Only .txt Files"))
        try await waitFor("only txt") { self.names() == ["dest", "Photos", "sub", "b.txt", "c.txt", "notes.txt"] }
        model.filter.clearAll()
        try await waitFor("cleared") { self.names() == Self.rootListing }
        select("b.txt")
        menu = browser.contextMenu()
        try perform(menuItem(menu, "Hide .txt Files"))
        try await waitFor("txt hidden") { !self.names().contains { $0.hasSuffix(".txt") } && self.names().count == 7 }
        try check(model.filter.excludeExtensions, "not an exclude filter")
        select("a.jpg", "photo.png")
        menu = browser.contextMenu()
        try check(menuItem(menu, "Rename…")?.isEnabled == false, "Rename enabled for two items")
        try check(menuItem(menu, "Show Only Images") != nil, "no Show Only Images")
    }

    private func newTab() async throws {
        try await press("cmd+t")
        try await waitFor("second tab") { (self.window.tabbedWindows?.count ?? 1) == 2 }
        let tab = window.tabbedWindows!.first { $0 !== window }!
        let other = (tab.windowController as? BrowserWindowController)?.browser
        try check(other?.model.location == model.location, "tab opened at \(other?.model.location.path ?? "-")")
        try check(NSApp.keyWindow === tab, "new tab isn't active")
        tab.performClose(nil)
        try await waitFor("tab closed") { (self.window.tabbedWindows?.count ?? 1) == 1 }
        window.makeKeyAndOrderFront(nil)
    }

    /// Scrolling reuses cells and cancels their pending thumbnails; those must still load later.
    private func thumbnailsAfterScrolling() async throws {
        let many = root.deletingLastPathComponent().appendingPathComponent("many", isDirectory: true)
        if !FileManager.default.fileExists(atPath: many.path) {
            try FileManager.default.createDirectory(at: many, withIntermediateDirectories: true)
            let colors: [NSColor] = [.systemRed, .systemOrange, .systemYellow, .systemGreen, .systemTeal, .systemBlue,
                                     .systemPurple, .systemPink]
            for i in 0..<240 {
                let data = Self.image(colors[i % colors.count].blended(withFraction: Double(i) / 300, of: .black)!,
                                      i % 2 == 0 ? .png : .jpeg)
                try data.write(to: many.appendingPathComponent(String(format: "img_%03d.%@", i, i % 2 == 0 ? "png" : "jpg")))
            }
        }
        browser.setViewMode(.grid)
        browser.navigate(to: many)
        try await waitLoaded()
        try await waitFor("240 images") { self.names().count == 240 }
        let cv = browser.gridVC.collectionView
        let clip = cv.enclosingScrollView!.contentView
        func scroll(to y: CGFloat) {
            clip.scroll(to: NSPoint(x: 0, y: max(0, min(y, cv.frame.height - clip.bounds.height))))
            cv.enclosingScrollView!.reflectScrolledClipView(clip)
            cv.layoutSubtreeIfNeeded()
        }
        func visibleCells() -> [GridItem] { cv.visibleItems().compactMap { $0 as? GridItem } }
        // Fling down and back up, faster than thumbnails can finish.
        for y in stride(from: 0, through: cv.frame.height, by: 120) {
            scroll(to: y)
            try await pause(0.01)
        }
        for y in stride(from: cv.frame.height, through: 0, by: -120) {
            scroll(to: y)
            try await pause(0.01)
        }
        scroll(to: 0)
        try await waitFor("thumbnails at the top", timeout: 8) {
            let cells = visibleCells()
            return !cells.isEmpty && cells.allSatisfy(\.showsThumbnail)
        }
        scroll(to: cv.frame.height / 2)
        try await waitFor("thumbnails in the middle", timeout: 8) {
            let cells = visibleCells()
            return !cells.isEmpty && cells.allSatisfy(\.showsThumbnail)
        }
    }

    private func trashRow() -> Int? {
        let sidebar = browser.sidebarVC
        return sidebar.rows.indices.first { sidebar.place(at: $0)?.section == .trash }
    }

    private func trashPlace() async throws {
        try check(trashRow() != nil, "no Trash in the sidebar")
        try await press("cmd+shift+t")
        try await waitFor("the (empty) Trash") { Places.isTrash(self.model.location) && !self.model.isLoading }
        try await waitFor("empty message") { self.browser.contentVC.shownMessage == "The Trash is empty." }
        try check(browser.sidebarVC.tableView.selectedRow == trashRow(), "sidebar doesn't highlight the Trash")
        try check(window.title == "FakeTrash", "window title \(window.title)")

        try await press("cmd+[")
        try await waitFor("back") { self.model.location == self.root.standardizedFileURL }
        select("b.txt")
        try await press("backspace")
        try await waitFor("b.txt trashed") { !self.exists("b.txt") }
        browser.sidebarVC.tableView.selectRowIndexes([trashRow()!], byExtendingSelection: false)
        try await waitFor("Trash from the sidebar") { Places.isTrash(self.model.location) && self.names() == ["b.txt"] }
        try check(browser.contentVC.shownMessage == nil, "message over a non-empty Trash")

        select("b.txt")
        let trashItem = menuItem(NSApp.mainMenu!, "Move to Trash")!
        try check(!browser.validateMenuItem(trashItem), "Move to Trash enabled inside the Trash")
        try await press("backspace")
        try await pause(0.4)
        try check(trashed() == ["b.txt"], "trash holds \(trashed())")
        try check(names() == ["b.txt"], "listing \(names())")
    }

    private func dropOnTrash() async throws {
        let sidebar = browser.sidebarVC
        let row = trashRow()!
        let drag = FakeDrag(urls: [url("c.txt"), url("data.json")], mask: [.copy, .move, .generic], window: window)
        let op = sidebar.tableView(sidebar.tableView, validateDrop: drag, proposedRow: row, proposedDropOperation: .on)
        try check(op == .move, "drop on Trash: \(op)")
        let copyOnly = FakeDrag(urls: [url("c.txt")], mask: [.copy], window: window)
        try check(sidebar.tableView(sidebar.tableView, validateDrop: copyOnly, proposedRow: row, proposedDropOperation: .on) == [],
                  "a copy-only drag shouldn't trash")
        try check(sidebar.tableView(sidebar.tableView, acceptDrop: drag, row: row, dropOperation: .on), "drop refused")
        try await waitFor("both trashed") { !self.exists("c.txt") && !self.exists("data.json") }
        try check(trashed() == ["c.txt", "data.json"], "trash holds \(trashed())")
        try check(model.location == root.standardizedFileURL, "dropping navigated away")
        try await waitFor("listing updated") { !self.names().contains("c.txt") }
        try await press("cmd+z")
        try await waitFor("undo restores both") { self.exists("c.txt") && self.exists("data.json") }
    }

    private func trashWithoutAccess() async throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: trash.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: trash.path) }
        try await press("cmd+shift+t")
        try await waitFor("load error") { Places.isTrash(self.model.location) && self.model.loadError != nil }
        try check(model.loadErrorIsPermission, "not recognised as a permission error: \(model.loadError ?? "-")")
        try await waitFor("explanation") { self.browser.contentVC.shownMessage?.contains("Full Disk Access") == true }
        let buttons = browser.contentVC.shownButtons.map(\.title)
        try check(buttons == ["Open in Finder", "Open Privacy Settings"], "buttons \(buttons)")
    }

    private func uniqueShortcuts() async throws {
        var seen: [String: String] = [:]
        var clashes: [String] = []
        for item in Self.menuItems(NSApp.mainMenu!) {
            guard let key = Self.shortcut(of: item) else { continue }
            if let other = seen[key], other != item.title { clashes.append("\(key): \(other) / \(item.title)") }
            seen[key] = item.title
        }
        try check(clashes.isEmpty, "clashes: \(clashes)")
        try check(seen.count > 40, "only \(seen.count) shortcuts found")
    }

    private func newWindow() async throws {
        try await press("cmd+n")
        try await waitFor("a second window") {
            NSApp.windows.contains { $0 !== self.window && $0.isVisible && $0.windowController is BrowserWindowController }
        }
        let other = NSApp.windows.first { $0 !== window && $0.isVisible && $0.windowController is BrowserWindowController }!
        try check((window.tabbedWindows?.count ?? 1) == 1, "the new window joined the tab bar (\(window.tabbedWindows?.count ?? 0) tabs)")
        try check((other.tabbedWindows?.count ?? 1) == 1, "the new window has tabs")
        try check(other.frame.origin != window.frame.origin, "the new window sits exactly on top of the old one")
        try check((other.windowController as? BrowserWindowController)?.browser.model.location == model.location,
                  "new window opened elsewhere")
        // It can still take tabs.
        try await press("cmd+t")
        try await waitFor("a tab in the new window") { (other.tabbedWindows?.count ?? 1) == 2 }
        for w in other.tabbedWindows ?? [other] { w.close() }
        window.makeKeyAndOrderFront(nil)
        try await waitFor("back to one window") {
            !NSApp.windows.contains { $0 !== self.window && $0.isVisible && $0.windowController is BrowserWindowController }
        }
    }

    private func gridShiftClick() async throws {
        try await press("cmd+1")
        try await pause(0.3)
        let grid = browser.gridVC
        let cv = grid.collectionView
        let columns = grid.columnsCount()
        try check(columns < 8, "need several rows; \(columns) columns")
        func clickItem(_ i: Int, _ mods: NSEvent.ModifierFlags = []) async throws {
            let f = cv.frameForItem(at: i)
            await click(cv, at: NSPoint(x: f.midX, y: f.midY), modifiers: mods)
            try await pause(0.25)
        }
        func indexes() -> [Int] { cv.selectionIndexPaths.map(\.item).sorted() }

        try await clickItem(7, .shift)
        try check(indexes() == [7], "Shift-click with nothing selected: \(indexes())")
        try await clickItem(1)
        try check(indexes() == [1], "plain click: \(indexes())")
        try await clickItem(8, .shift)
        try check(indexes() == Array(1...8), "Shift-click range across rows: \(indexes())")
        try await clickItem(3, .shift)
        try check(indexes() == Array(1...3), "Shift-click again re-ranges from the same anchor: \(indexes())")
        try await clickItem(6, .command)
        try check(indexes() == [1, 2, 3, 6], "⌘-click adds: \(indexes())")
        try await clickItem(8, .shift)
        try check(indexes() == [6, 7, 8], "Shift-click from the ⌘-clicked item: \(indexes())")
        try await clickItem(0, [.shift, .command])
        try check(indexes() == Array(0...8), "⌘⇧-click adds a range: \(indexes())")
        try await clickItem(4)
        try check(indexes() == [4], "plain click on a selected item: \(indexes())")
        try await clickItem(2, .shift)
        try check(indexes() == [2, 3, 4], "range from the newly clicked item: \(indexes())")
        try await press("shift+right")
        try check(indexes() == [3, 4], "Shift-arrow continues from the same anchor: \(indexes())")
    }

    private func filtersAndPreview() async throws {
        try await press("cmd+shift+f")
        try await waitFor("filters panel") { self.browser.isShowingFilterPopover }
        let pop = browser.filterPopover!.contentViewController!.view.window!.frame
        let button = browser.filterBar.filtersButton
        let buttonOnScreen = window.convertToScreen(button.convert(button.bounds, to: nil))
        try check(pop.maxY <= buttonOnScreen.minY + 2, "panel \(pop) not under the Filters button \(buttonOnScreen)")
        browser.filterPopover?.close()
        let before = browser.filterBar.previewButton.state
        try await press("cmd+shift+p")
        try check(browser.filterBar.previewButton.state != before, "preview pane didn't toggle")
        try await press("cmd+shift+p")
        try check(browser.filterBar.previewButton.state == before, "preview pane didn't toggle back")
    }
}

/// A stand-in for a drag session: just a pasteboard and the operations the source allows.
final class FakeDrag: NSObject, NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    let draggingSourceOperationMask: NSDragOperation
    weak var draggingDestinationWindow: NSWindow?

    init(urls: [URL], mask: NSDragOperation, window: NSWindow?) {
        draggingPasteboard = NSPasteboard(name: .init("local.sift.uitests.drag.\(UUID().uuidString)"))
        draggingPasteboard.clearContents()
        draggingPasteboard.writeObjects(urls as [NSURL])
        draggingSourceOperationMask = mask
        draggingDestinationWindow = window
    }

    deinit { draggingPasteboard.releaseGlobally() }

    var draggingLocation: NSPoint { .zero }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var draggingFormation: NSDraggingFormation = .none
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?,
                                classes classArray: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}
