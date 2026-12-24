import AppKit
import SiftCore

@main
final class AppDelegate: NSObject, NSApplicationDelegate {
    static var shared: AppDelegate!
    private var controllers: [BrowserWindowController] = []
    private let automation = Automation(arguments: CommandLine.arguments)

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        shared = delegate
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.build()
        FileOperations.onUndoError = { error in
            DispatchQueue.main.async { FileOps.present(error, in: NSApp.keyWindow) }
        }
        NSWindow.allowsAutomaticWindowTabbing = true
        if TestMode.isActive {
            runUITests()
            return
        }
        let start = automation.openPath ?? Prefs.lastLocation.flatMap { url in
            FileManager.default.fileExists(atPath: url.path) ? url : nil
        } ?? FileManager.default.homeDirectoryForCurrentUser
        let wc = openWindow(at: start)
        NSApp.activate()
        if automation.isActive { automation.run(on: wc) }
    }

    /// `--ui-tests WORKDIR [--only NAME]`: see UITestRunner.
    @MainActor private func runUITests() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--ui-tests"), i + 1 < args.count else {
            print("usage: Sift --ui-tests WORKDIR [--only NAME]")
            exit(2)
        }
        let only = args.firstIndex(of: "--only").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
        let root = UITestRunner.setUp(workDir: URL(fileURLWithPath: args[i + 1], isDirectory: true))
        let wc = openWindow(at: root)
        NSApp.activate()
        UITestRunner(root: root, controller: wc, only: only).run()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Quitting during a copy or move asks first, then cancels it (the item being copied is
    /// removed, finished ones stay) and quits once it has stopped.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let running = TransferController.active
        guard !running.isEmpty else { return .terminateNow }
        if !TestMode.isActive {
            let alert = NSAlert()
            alert.messageText = "Stop the copy and quit?"
            alert.informativeText = "Items that haven’t been copied or moved yet will stay where they are."
            alert.addButton(withTitle: "Stop and Quit")
            alert.addButton(withTitle: "Continue").keyEquivalent = "\u{1b}"
            guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        }
        TransferController.whenAllFinished = { NSApp.reply(toApplicationShouldTerminate: true) }
        for transfer in running { transfer.cancel(nil) }
        return .terminateLater
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    /// Folders dropped on the Dock icon or opened with `open -a Sift <folder>`.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
            if isDir.boolValue {
                openWindow(at: url)
            } else {
                openWindow(at: url.deletingLastPathComponent()).browser.model.reload(selecting: [url])
            }
        }
    }

    @discardableResult
    func openWindow(at url: URL) -> BrowserWindowController {
        let wc = makeController(at: url)
        // A separate window, whatever the system "prefer tabs" setting says (⌘T is for tabs).
        // Afterwards it may take part in tabbing again (⌘T, Window → Merge All Windows).
        wc.window?.tabbingMode = .disallowed
        wc.showWindow(nil)
        wc.window?.tabbingMode = .automatic
        return wc
    }

    func openTab(at url: URL, from window: NSWindow?) {
        let wc = makeController(at: url)
        if let window, let newWindow = wc.window {
            window.addTabbedWindow(newWindow, ordered: .above)
            newWindow.makeKeyAndOrderFront(nil)
        } else {
            wc.showWindow(nil)
        }
    }

    func makeController(at url: URL) -> BrowserWindowController {
        let wc = BrowserWindowController(location: url)
        if let front = NSApp.keyWindow ?? controllers.last?.window, let window = wc.window {
            window.setFrame(front.frame, display: false)
            window.setFrameTopLeftPoint(front.cascadeTopLeft(from: NSPoint(x: front.frame.minX, y: front.frame.maxY)))
        }
        controllers.append(wc)
        return wc
    }

    func windowClosed(_ wc: BrowserWindowController) {
        controllers.removeAll { $0 === wc }
    }

    private var frontLocation: URL {
        (NSApp.keyWindow?.windowController as? BrowserWindowController)?.browser.model.location
            ?? FileManager.default.homeDirectoryForCurrentUser
    }

    @objc func newWindow(_ sender: Any?) {
        openWindow(at: frontLocation)
    }

    /// ⌘T when no window is open.
    @objc func newWindowForTab(_ sender: Any?) {
        openWindow(at: frontLocation)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { openWindow(at: Prefs.lastLocation ?? FileManager.default.homeDirectoryForCurrentUser) }
        return true
    }
}

final class BrowserWindowController: NSWindowController, NSWindowDelegate {
    let browser: BrowserViewController

    init(location: URL) {
        browser = BrowserViewController(location: location)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 740),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.contentViewController = browser
        window.tabbingMode = .automatic
        window.tabbingIdentifier = "SiftBrowser"
        window.minSize = NSSize(width: 760, height: 420)
        window.title = FileManager.default.displayName(atPath: location.path)
        super.init(window: window)
        window.delegate = self
        if TestMode.isActive {
            window.center()
        } else {
            if !window.setFrameUsingName("SiftBrowserWindow") { window.center() }
            window.setFrameAutosaveName("SiftBrowserWindow")
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc override func newWindowForTab(_ sender: Any?) {
        AppDelegate.shared.openTab(at: browser.model.location, from: window)
    }

    func windowWillClose(_ notification: Notification) {
        AppDelegate.shared.windowClosed(self)
    }
}

// MARK: - Main menu

@MainActor
enum MainMenu {
    static func build() -> NSMenu {
        let main = NSMenu()
        typealias B = BrowserViewController

        let app = submenu(main, "Sift")
        app.add("About Sift", #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
        app.separator()
        app.add("Hide Sift", #selector(NSApplication.hide(_:)), key: "h")
        app.add("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), key: "h", mods: [.command, .option])
        app.add("Show All", #selector(NSApplication.unhideAllApplications(_:)))
        app.separator()
        app.add("Quit Sift", #selector(NSApplication.terminate(_:)), key: "q")

        let file = submenu(main, "File")
        file.add("New Window", #selector(AppDelegate.newWindow(_:)), key: "n")
        file.add("New Tab", #selector(NSResponder.newWindowForTab(_:)), key: "t")
        file.add("New Folder", #selector(B.newFolder(_:)), key: "n", mods: [.command, .shift])
        file.separator()
        file.add("Open", #selector(B.openSelection(_:)), key: "o")
        file.add("Open", #selector(B.openSelection(_:)), key: String(Character(UnicodeScalar(NSDownArrowFunctionKey)!)))
            .isHidden = true
        file.add("Open in New Tab", #selector(B.openSelectionInNewTab(_:)))
        file.add("Quick Look", #selector(B.toggleQuickLook(_:)), key: "y")
        file.separator()
        file.add("Rename…", #selector(B.renameSelection(_:)),
                 key: String(Character(UnicodeScalar(NSF2FunctionKey)!)), mods: [])
        file.add("Move to Trash", #selector(B.moveToTrash(_:)), key: "\u{8}")
        file.separator()
        file.add("Show in Finder", #selector(B.revealInFinder(_:)), key: "r", mods: [.command, .option])
        file.add("Add to Sidebar", #selector(B.addToSidebar(_:)), key: "t", mods: [.command, .control])
        file.separator()
        file.add("Close Window", #selector(NSWindow.performClose(_:)), key: "w")

        let edit = submenu(main, "Edit")
        edit.add("Undo", Selector(("undo:")), key: "z")
        edit.add("Redo", Selector(("redo:")), key: "z", mods: [.command, .shift])
        edit.separator()
        edit.add("Cut", #selector(NSText.cut(_:)), key: "x")
        edit.add("Copy", #selector(NSText.copy(_:)), key: "c")
        edit.add("Copy Path", #selector(B.copyPath(_:)), key: "c", mods: [.command, .option])
        edit.add("Paste", #selector(NSText.paste(_:)), key: "v")
        edit.add("Move Items Here", #selector(B.moveItemsHere(_:)), key: "v", mods: [.command, .option])
        edit.add("Select All", #selector(NSText.selectAll(_:)), key: "a")
        edit.separator()
        edit.add("Filter by Name…", #selector(B.focusSearch(_:)), key: "f")
        edit.add("Filters…", #selector(B.showFilters(_:)), key: "f", mods: [.command, .shift])
        edit.add("Clear All Filters", #selector(B.clearAllFilters(_:)), key: "k", mods: [.command, .option])

        let view = submenu(main, "View")
        view.add("as Thumbnails", #selector(B.showAsGrid(_:)), key: "1")
        view.add("as Details", #selector(B.showAsList(_:)), key: "2")
        view.separator()
        view.add("Bigger Thumbnails", #selector(B.biggerIcons(_:)), key: "+")
        view.add("Bigger Thumbnails", #selector(B.biggerIcons(_:)), key: "=").isHidden = true
        view.add("Smaller Thumbnails", #selector(B.smallerIcons(_:)), key: "-")
        view.separator()
        let sort = NSMenuItem(title: "Sort By", action: nil, keyEquivalent: "")
        let sortMenu = NSMenu()
        for key in SortKey.allCases {
            sortMenu.add(key.title, #selector(B.sortBy(_:)), represented: key.rawValue)
        }
        sortMenu.separator()
        sortMenu.add("Ascending", #selector(B.sortAscending(_:)))
        sortMenu.add("Descending", #selector(B.sortDescending(_:)))
        sortMenu.separator()
        sortMenu.add("Folders First", #selector(B.toggleFoldersFirst(_:)))
        sort.submenu = sortMenu
        view.addItem(sort)
        view.separator()
        view.add("Show Hidden Files", #selector(B.toggleHidden(_:)), key: ".", mods: [.command, .shift])
        view.add("Include Subfolders", #selector(B.toggleSubfolders(_:)), key: "r", mods: [.command, .shift])
        view.add("Always Show Folders", #selector(B.toggleFoldersVisible(_:)))
        view.add("Keep Filters When Changing Folder", #selector(B.toggleKeepFilters(_:)))
        view.separator()
        view.add("Hide Sidebar", #selector(B.toggleSidebarPane(_:)), key: "s", mods: [.command, .control])
        view.add("Show Preview Pane", #selector(B.togglePreviewPane(_:)), key: "p", mods: [.command, .shift])
        view.separator()
        view.add("Refresh", #selector(B.refresh(_:)), key: "r")
        view.add("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), key: "f", mods: [.command, .control])

        let go = submenu(main, "Go")
        go.add("Back", #selector(B.goBack(_:)), key: "[")
        go.add("Forward", #selector(B.goForward(_:)), key: "]")
        go.add("Enclosing Folder", #selector(B.goUp(_:)), key: String(Character(UnicodeScalar(NSUpArrowFunctionKey)!)))
        go.separator()
        let fm = FileManager.default
        let places: [(String, URL?, String)] = [
            ("Home", fm.homeDirectoryForCurrentUser, "h"),
            ("Desktop", fm.urls(for: .desktopDirectory, in: .userDomainMask).first, "d"),
            ("Documents", fm.urls(for: .documentDirectory, in: .userDomainMask).first, "o"),
            ("Downloads", fm.urls(for: .downloadsDirectory, in: .userDomainMask).first, "l"),
            ("Applications", URL(fileURLWithPath: "/Applications"), "a"),
        ]
        for (title, url, key) in places {
            go.add(title, #selector(B.goToPlace(_:)), key: key,
                   mods: key == "l" ? [.command, .option] : [.command, .shift], represented: url)
        }
        go.add("Trash", #selector(B.goToTrash(_:)), key: "t", mods: [.command, .shift])
        go.separator()
        go.add("Go to Folder…", #selector(B.editAddress(_:)), key: "g", mods: [.command, .shift])
        go.add("Edit Address", #selector(B.editAddress(_:)), key: "l")

        let window = submenu(main, "Window")
        window.add("Minimize", #selector(NSWindow.performMiniaturize(_:)), key: "m")
        window.add("Zoom", #selector(NSWindow.performZoom(_:)))
        window.separator()
        window.add("Bring All to Front", #selector(NSApplication.arrangeInFront(_:)))
        NSApp.windowsMenu = window

        return main
    }

    private static func submenu(_ main: NSMenu, _ title: String) -> NSMenu {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let menu = NSMenu(title: title)
        item.submenu = menu
        main.addItem(item)
        return menu
    }
}
