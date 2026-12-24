import AppKit
import SiftCore

enum ViewMode: String {
    case list, grid
}

/// The two interchangeable content views (details list and thumbnail grid).
@MainActor
protocol ContentPane: AnyObject {
    var view: NSView { get }
    /// The view that should become first responder.
    var focusView: NSView { get }
    var selectedItems: [FileItem] { get }
    /// The keyboard cursor (last clicked / moved-to item).
    var focusedItem: FileItem? { get }
    /// `selecting` nil keeps the current selection (by URL).
    func setItems(_ items: [FileItem], selecting: Set<URL>?, reveal: URL?)
    func select(urls: [URL], reveal: Bool)
    func scrollToTop()
    func forwardKey(_ event: NSEvent)
    func screenRect(for url: URL) -> NSRect?
}

/// Keys handled the same way in both panes (Windows Explorer conventions).
enum KeyAction {
    case open, quickLook, goUp, trash, rename, back, forward, escape, refresh, none
}

func cleanModifiers(_ event: NSEvent) -> NSEvent.ModifierFlags {
    event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function, .capsLock])
}

func commonKeyAction(_ event: NSEvent) -> KeyAction {
    let mods = cleanModifiers(event)
    switch event.keyCode {
    case 36, 76: return mods.isEmpty ? .open : .none          // Return / Enter
    case 49: return mods.isEmpty ? .quickLook : .none         // Space
    case 51: return mods.isEmpty ? .trash : .none             // ⌫, the Mac "delete" key (⌘⌫ via the menu)
    case 117: return mods.isEmpty ? .trash : .none            // Forward delete
    case 120: return mods.isEmpty ? .rename : .none           // F2
    case 96: return mods.isEmpty ? .refresh : .none           // F5
    case 53: return .escape
    case 123 where mods == .option: return .back              // ⌥←
    case 124 where mods == .option: return .forward           // ⌥→
    case 126 where mods == .option: return .goUp              // ⌥↑
    default: return .none
    }
}

/// NSButton that runs a closure.
final class ClosureButton: NSButton {
    var handler: (() -> Void)?

    convenience init(title: String, symbol: String? = nil, handler: @escaping () -> Void) {
        self.init(frame: .zero)
        self.title = title
        if let symbol { image = NSImage(systemSymbolName: symbol, accessibilityDescription: title) }
        imagePosition = title.isEmpty ? .imageOnly : .imageLeading
        bezelStyle = .push
        self.handler = handler
        target = self
        action = #selector(fire)
    }

    @objc private func fire() { handler?() }
}

/// Return and Esc in a text field inside an alert press the alert's buttons, whatever the
/// field editor would otherwise do with them.
final class PromptFieldDelegate: NSObject, NSTextFieldDelegate {
    private weak var confirm: NSButton?
    private weak var cancel: NSButton?

    init(confirm: NSButton?, cancel: NSButton?) {
        self.confirm = confirm
        self.cancel = cancel
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            confirm?.performClick(nil)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            cancel?.performClick(nil)
            return true
        default:
            return false
        }
    }
}

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

extension NSImage {
    static func symbol(_ name: String, _ description: String? = nil, size: CGFloat? = nil,
                       weight: NSFont.Weight = .regular) -> NSImage? {
        let img = NSImage(systemSymbolName: name, accessibilityDescription: description)
        guard let size else { return img }
        return img?.withSymbolConfiguration(.init(pointSize: size, weight: weight))
    }
}

extension NSMenu {
    @discardableResult
    func add(_ title: String, _ action: Selector?, key: String = "", mods: NSEvent.ModifierFlags = .command,
             target: AnyObject? = nil, represented: Any? = nil, symbol: String? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = key.isEmpty ? [] : mods
        item.target = target
        item.representedObject = represented
        if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        addItem(item)
        return item
    }

    func separator() { addItem(.separator()) }
}

/// Set when the app runs its UI tests (`--ui-tests DIR`): settings go to a separate
/// defaults domain and nothing is autosaved, so tests neither see nor change the user's setup.
enum TestMode {
    static let isActive = CommandLine.arguments.contains("--ui-tests")
    static let defaultsSuite = "local.sift.browser.uitests"
}

/// Well-known folders.
enum Places {
    /// UI tests point the Trash at a stand-in folder.
    static var trashOverride: URL?

    static var trash: URL {
        trashOverride ?? FileManager.default.urls(for: .trashDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash", isDirectory: true)
    }

    static func isTrash(_ url: URL) -> Bool {
        url.standardizedFileURL.path == trash.standardizedFileURL.path
    }

    /// True for items inside the Trash (not the Trash itself).
    static func isInTrash(_ url: URL) -> Bool {
        url.standardizedFileURL.path.hasPrefix(trash.standardizedFileURL.path + "/")
    }

    /// Opens the Trash in Finder (which can always show it).
    static func openTrashInFinder() {
        let finder = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")
        NSWorkspace.shared.open([trash], withApplicationAt: finder, configuration: NSWorkspace.OpenConfiguration())
    }

    static func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// User defaults wrapper.
enum Prefs {
    private static let d: UserDefaults = TestMode.isActive ? UserDefaults(suiteName: TestMode.defaultsSuite)! : .standard

    /// Forgets every setting (UI tests start from defaults).
    static func reset() {
        if TestMode.isActive { d.removePersistentDomain(forName: TestMode.defaultsSuite) }
    }

    static var lastLocation: URL? {
        get { d.string(forKey: "lastLocation").map { URL(fileURLWithPath: $0, isDirectory: true) } }
        set { d.set(newValue?.path, forKey: "lastLocation") }
    }

    static var viewMode: ViewMode {
        get { ViewMode(rawValue: d.string(forKey: "viewMode") ?? "") ?? .list }
        set { d.set(newValue.rawValue, forKey: "viewMode") }
    }

    static var iconSize: Double {
        get { d.object(forKey: "iconSize") as? Double ?? 112 }
        set { d.set(newValue, forKey: "iconSize") }
    }

    static var showHidden: Bool {
        get { d.bool(forKey: "showHidden") }
        set { d.set(newValue, forKey: "showHidden") }
    }

    static var foldersAlwaysVisible: Bool {
        get { d.object(forKey: "foldersAlwaysVisible") as? Bool ?? true }
        set { d.set(newValue, forKey: "foldersAlwaysVisible") }
    }

    static var previewVisible: Bool {
        get { d.object(forKey: "previewVisible") as? Bool ?? true }
        set { d.set(newValue, forKey: "previewVisible") }
    }

    static var patternMode: PatternMode {
        get { PatternMode(rawValue: d.string(forKey: "patternMode") ?? "") ?? .glob }
        set { d.set(newValue.rawValue, forKey: "patternMode") }
    }

    static var sort: SortSpec {
        get {
            SortSpec(key: SortKey(rawValue: d.string(forKey: "sortKey") ?? "") ?? .name,
                     ascending: d.object(forKey: "sortAscending") as? Bool ?? true,
                     foldersFirst: d.object(forKey: "foldersFirst") as? Bool ?? true)
        }
        set {
            d.set(newValue.key.rawValue, forKey: "sortKey")
            d.set(newValue.ascending, forKey: "sortAscending")
            d.set(newValue.foldersFirst, forKey: "foldersFirst")
        }
    }

    static var pinned: [URL] {
        get { (d.stringArray(forKey: "pinnedFolders") ?? []).map { URL(fileURLWithPath: $0, isDirectory: true) } }
        set {
            d.set(newValue.map(\.path), forKey: "pinnedFolders")
            NotificationCenter.default.post(name: .pinnedFoldersChanged, object: nil)
        }
    }
}

extension Notification.Name {
    static let pinnedFoldersChanged = Notification.Name("SiftPinnedFoldersChanged")
}
