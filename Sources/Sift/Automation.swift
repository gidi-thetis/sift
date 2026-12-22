import AppKit
import Quartz
import SiftCore

/// Command-line hooks used for scripted checks and screenshots, e.g.
///
///     Sift --open ~/Pictures --mode grid --keys "right right down" --print-selection --snapshot /tmp/s.png --quit
///
/// Options: --open PATH, --mode grid|list, --icon-size N, --size WxH, --pattern TEXT,
/// --ext jpg,png, --keys "k k …" (left right up down home end space return shift+right …),
/// --popover FACET|all, --print-selection, --snapshot PNG, --quit
struct Automation {
    var openPath: URL?
    var mode: ViewMode?
    var iconSize: Double?
    var windowSize: NSSize?
    var pattern: String?
    var extensions: [String] = []
    var keys: [String] = []
    var popover: String?
    var printSelection = false
    var snapshot: String?
    var quit = false
    var recursive = false

    var isActive: Bool {
        mode != nil || iconSize != nil || windowSize != nil || pattern != nil || !extensions.isEmpty
            || !keys.isEmpty || popover != nil || printSelection || snapshot != nil || recursive
    }

    init(arguments: [String]) {
        var it = arguments.dropFirst().makeIterator()
        while let arg = it.next() {
            switch arg {
            case "--open": openPath = it.next().map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            case "--mode": mode = it.next().flatMap(ViewMode.init(rawValue:))
            case "--icon-size": iconSize = it.next().flatMap(Double.init)
            case "--size":
                if let parts = it.next()?.split(separator: "x"), parts.count == 2,
                   let w = Double(parts[0]), let h = Double(parts[1]) {
                    windowSize = NSSize(width: w, height: h)
                }
            case "--pattern": pattern = it.next()
            case "--ext": extensions = it.next()?.split(separator: ",").map(String.init) ?? []
            case "--keys": keys = it.next()?.split(separator: " ").map(String.init) ?? []
            case "--popover": popover = it.next()
            case "--print-selection": printSelection = true
            case "--snapshot": snapshot = it.next()
            case "--quit": quit = true
            case "--recursive": recursive = true
            default: break
            }
        }
    }

    @MainActor
    func run(on wc: BrowserWindowController) {
        guard let window = wc.window else { return }
        let browser = wc.browser
        if let windowSize { window.setContentSize(windowSize) }
        if let mode { browser.setViewMode(mode) }
        if let iconSize { browser.gridVC.iconSize = CGFloat(iconSize) }
        if let pattern { browser.model.filter.pattern = pattern }
        if !extensions.isEmpty { browser.model.filter.extensions = Set(extensions) }
        if recursive { browser.model.setRecursive(true) }

        // Give the folder time to load and thumbnails time to render.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            window.makeFirstResponder(browser.activePane.focusView)
            Self.send(keys[...], window: window) {
                finish(window: window, browser: browser)
            }
        }
    }

    /// Sends keys one at a time to whichever window is key (the Quick Look panel once it's open).
    @MainActor
    private static func send(_ keys: ArraySlice<String>, window: NSWindow, done: @escaping () -> Void) {
        guard let key = keys.first else {
            done()
            return
        }
        let target = NSApp.keyWindow ?? window
        if ProcessInfo.processInfo.environment["SIFT_DEBUG_KEYS"] != nil {
            print("KEY \(key) -> \(target.className) active=\(NSApp.isActive)")
        }
        if let event = keyEvent(key, window: target) { NSApp.sendEvent(event) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            send(keys.dropFirst(), window: window, done: done)
        }
    }

    @MainActor
    private func finish(window: NSWindow, browser: BrowserViewController) {
        do {
            if printSelection {
                if QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible {
                    let shown = (panel.currentPreviewItem?.previewItemURL)?.lastPathComponent ?? "-"
                    print("QUICKLOOK: visible, showing \(shown)")
                }
                let names = browser.activePane.selectedItems.map(\.name)
                print("LOCATION: \(browser.model.location.lastPathComponent)")
                print("SELECTION: \(names.joined(separator: ", "))")
                print("VISIBLE: \(browser.model.visibleItems.count) of \(browser.model.allItems.count)")
                print("ORDER: \(browser.model.visibleItems.prefix(12).map(\.name).joined(separator: ", "))")
                if browser.viewMode == .grid { print("COLUMNS: \(browser.gridVC.columnsCount())") }
                fflush(stdout)
            }
            if let popover {
                let facet = FilterFacet(rawValue: popover)
                if let facet, browser.viewMode == .list,
                   let header = browser.listVC.tableView.headerView,
                   let col = ListViewController.columns.firstIndex(where: { $0.facet == facet }) {
                    let index = browser.listVC.tableView.column(withIdentifier: .init(ListViewController.columns[col].id))
                    browser.presentFilter(facet, single: true, relativeTo: header.headerRect(ofColumn: index), of: header)
                } else {
                    browser.showFilters(nil)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                if let snapshot { Self.snapshot(window: window, to: snapshot) }
                if quit { NSApp.terminate(nil) }
            }
        }
    }

    private static let keyCodes: [String: (UInt16, Int)] = [
        "left": (123, NSLeftArrowFunctionKey), "right": (124, NSRightArrowFunctionKey),
        "down": (125, NSDownArrowFunctionKey), "up": (126, NSUpArrowFunctionKey),
        "home": (115, NSHomeFunctionKey), "end": (119, NSEndFunctionKey),
        "pageup": (116, NSPageUpFunctionKey), "pagedown": (121, NSPageDownFunctionKey),
        "space": (49, 0x20), "return": (36, 0x0D), "backspace": (51, 0x7F), "escape": (53, 0x1B),
        "tab": (48, 0x09), "delete": (117, NSDeleteFunctionKey), "f2": (120, NSF2FunctionKey),
        "f5": (96, NSF5FunctionKey),
    ]

    /// Real key codes (ANSI layout) so shortcuts and text input see what a keyboard would send.
    private static let characterCodes: [Character: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12,
        "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23,
        "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34,
        "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46,
        ".": 47, "`": 50,
    ]

    @MainActor
    static func keyEvent(_ spec: String, window: NSWindow) -> NSEvent? {
        var parts = spec.lowercased().split(separator: "+").map(String.init)
        guard let name = parts.popLast() else { return nil }
        var mods: NSEvent.ModifierFlags = []
        for p in parts {
            switch p {
            case "shift": mods.insert(.shift)
            case "cmd": mods.insert(.command)
            case "alt", "opt": mods.insert(.option)
            case "ctrl": mods.insert(.control)
            default: break
            }
        }
        let code: UInt16
        let chars: String
        if let (c, scalar) = keyCodes[name] {
            code = c
            chars = String(Character(UnicodeScalar(scalar)!))
            if (123...126).contains(c) { mods.insert(.numericPad) }
            if scalar >= 0xF700 { mods.insert(.function) }
        } else if name.count == 1, let character = name.first {
            code = characterCodes[character] ?? 0
            // Like a keyboard: Shift capitalizes letters (so ⇧⌘Z isn't taken for ⌘Z).
            chars = mods.contains(.shift) && character.isLetter ? name.uppercased() : name
        } else {
            return nil
        }
        return NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                windowNumber: window.windowNumber, context: nil, characters: chars,
                                charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)
    }

    @MainActor
    static func snapshot(window: NSWindow, to path: String) {
        var views: [(NSView, String)] = []
        if let frame = window.contentView?.superview { views.append((frame, path)) }
        if let browser = window.contentViewController as? BrowserViewController {
            views.append((browser.sidebarVC.view, path.replacingOccurrences(of: ".png", with: "-sidebar.png")))
        }
        // Popovers live in their own windows; save them next to the main snapshot.
        for w in NSApp.windows where w !== window {
            print("WINDOW: \(w.className) visible=\(w.isVisible) frame=\(w.frame)")
        }
        for w in NSApp.windows where w !== window && w.isVisible && w.className.contains("Popover") {
            if let v = w.contentView {
                views.append((v, path.replacingOccurrences(of: ".png", with: "-popover.png")))
            }
        }
        for (view, out) in views {
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: rep)
            if let data = rep.representation(using: .png, properties: [:]) {
                try? data.write(to: URL(fileURLWithPath: out))
                print("SNAPSHOT: \(out)")
            }
        }
        fflush(stdout)
    }
}
