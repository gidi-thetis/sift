import Foundation

/// File system operations (UI-free, so they can be unit tested). Undo/redo is registered on the
/// given UndoManager; call from the main thread except for `execute`, which may run anywhere.
public enum FileOperations {
    private final class UndoTarget: NSObject {}
    private static let undoTarget = UndoTarget()

    /// Called when an undo/redo step fails (e.g. the trashed file was emptied from the Trash).
    nonisolated(unsafe) public static var onUndoError: ((Error) -> Void)?

    /// Moves one item to the Trash and returns where it went. Replaceable for tests.
    nonisolated(unsafe) public static var trashItem: (URL) throws -> URL? = systemTrash

    public static func systemTrash(_ url: URL) throws -> URL? {
        var resulting: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &resulting)
        return resulting as URL?
    }

    static func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    // MARK: Naming

    /// "name copy.ext", "name copy 2.ext", … — the first name not on disk and not in `reserved`.
    public static func uniqueDestination(for name: String, in dir: URL, suffix: String = " copy",
                                         reserved: Set<String> = []) -> URL {
        func taken(_ url: URL) -> Bool { exists(url) || reserved.contains(url.path) }
        let first = dir.appendingPathComponent(name)
        if !taken(first) { return first }
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var i = 1
        while true {
            let stem = i == 1 ? "\(base)\(suffix)" : "\(base)\(suffix) \(i)"
            let candidate = dir.appendingPathComponent(ext.isEmpty ? stem : "\(stem).\(ext)")
            if !taken(candidate) { return candidate }
            i += 1
        }
    }

    /// Nil if `name` is usable as a file name, otherwise a message for the user.
    public static func validateName(_ name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "Please enter a name." }
        if trimmed.contains("/") { return "Names can't contain “/”." }
        if trimmed == "." || trimmed == ".." { return "“\(trimmed)” is reserved by the system." }
        if trimmed.utf8.count > 255 { return "That name is too long." }
        return nil
    }

    // MARK: Undoable operations

    /// Registers an undo that moves `from` back to `to`, and a redo that reverses it again.
    private static func registerMove(from: URL, to: URL, undo: UndoManager?, name: String) {
        guard let undo else { return }
        undo.registerUndo(withTarget: undoTarget) { _ in
            do {
                try FileManager.default.moveItem(at: from, to: to)
                registerMove(from: to, to: from, undo: undo, name: name)
            } catch {
                onUndoError?(error)
            }
        }
        undo.setActionName(name)
    }

    /// Moves items to the Trash. Returns where they ended up. Undo puts them back.
    @discardableResult
    public static func trash(_ urls: [URL], undo: UndoManager?) throws -> [URL] {
        var trashed: [URL] = []
        for url in urls {
            if let location = try trashItem(url) {
                trashed.append(location)
                registerMove(from: location, to: url, undo: undo, name: "Move to Trash")
            }
        }
        return trashed
    }

    public static func rename(_ url: URL, to newName: String, undo: UndoManager?) throws -> URL {
        if let problem = validateName(newName) {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteInvalidFileNameError,
                          userInfo: [NSLocalizedDescriptionKey: problem])
        }
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        let dest = url.deletingLastPathComponent().appendingPathComponent(name)
        if dest.path == url.path { return url }
        let caseOnly = dest.path.lowercased() == url.path.lowercased()
        if exists(dest) && !caseOnly {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteFileExistsError, userInfo: [
                NSLocalizedDescriptionKey: "The name “\(name)” is already taken. Please choose a different name.",
            ])
        }
        if caseOnly {
            // FileManager refuses "a.txt" → "A.txt" on case-insensitive volumes; rename(2) does it.
            guard Foundation.rename(url.path, dest.path) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        } else {
            try FileManager.default.moveItem(at: url, to: dest)
        }
        registerMove(from: dest, to: url, undo: undo, name: "Rename")
        return dest
    }

    public static func newFolder(in dir: URL, undo: UndoManager?) throws -> URL {
        var url = dir.appendingPathComponent("New Folder", isDirectory: true)
        var i = 2
        while exists(url) {
            url = dir.appendingPathComponent("New Folder \(i)", isDirectory: true)
            i += 1
        }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        undo?.registerUndo(withTarget: undoTarget) { _ in
            do {
                _ = try trashItem(url)
            } catch {
                onUndoError?(error)
            }
        }
        undo?.setActionName("New Folder")
        return url
    }

    // MARK: Copy / move

    public struct Transfer: Equatable, Sendable {
        public let source: URL
        public let destination: URL
    }

    /// Destinations for copying/moving `urls` into `dir`. Clashing names get " copy" suffixes;
    /// moving an item into the folder it is already in is dropped (nothing to do).
    public static func plan(_ urls: [URL], into dir: URL, move: Bool) -> [Transfer] {
        var plan: [Transfer] = []
        var reserved = Set<String>()
        let target = canonicalPath(dir)
        for src in urls {
            if move && canonicalPath(src.deletingLastPathComponent()) == target { continue }
            let dest = uniqueDestination(for: src.lastPathComponent, in: dir, reserved: reserved)
            reserved.insert(dest.path)
            plan.append(Transfer(source: src, destination: dest))
        }
        return plan
    }

    /// Performs a plan (safe on a background queue). Stops at the first error.
    public static func execute(_ plan: [Transfer], move: Bool) -> (done: [Transfer], error: Error?) {
        var done: [Transfer] = []
        for step in plan {
            do {
                if move {
                    try FileManager.default.moveItem(at: step.source, to: step.destination)
                } else {
                    try FileManager.default.copyItem(at: step.source, to: step.destination)
                }
                done.append(step)
            } catch {
                return (done, error)
            }
        }
        return (done, nil)
    }

    /// Undo for a finished transfer: copies go to the Trash, moved items go back where they were.
    public static func registerUndo(for done: [Transfer], move: Bool, undo: UndoManager?) {
        guard let undo, !done.isEmpty else { return }
        // Transfers finish asynchronously, outside the event that started them. Left to grouping
        // by event, the step would stay open until the next event and could swallow the next paste;
        // so make it a top-level group of its own.
        let groupsByEvent = undo.groupsByEvent
        if undo.groupingLevel == 0 { undo.groupsByEvent = false }
        defer { undo.groupsByEvent = groupsByEvent }
        undo.beginUndoGrouping()
        if move {
            for step in done {
                registerMove(from: step.destination, to: step.source, undo: undo, name: "Move")
            }
        } else {
            undo.registerUndo(withTarget: undoTarget) { _ in
                do {
                    try trash(done.map(\.destination), undo: nil)
                } catch {
                    onUndoError?(error)
                }
            }
        }
        undo.setActionName(move ? "Move" : "Copy")
        undo.endUndoGrouping()
    }

    public static func sameVolume(_ a: URL, _ b: URL) -> Bool {
        let ka = try? a.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject
        let kb = try? b.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject
        guard let ka, let kb else { return false }
        return ka.isEqual(kb)
    }

    static func canonicalPath(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }
}

/// What a drop should do, following Finder: move within a volume, copy across volumes,
/// Option-drag (source allows only copy) copies, ⌘-drag (only move) moves.
public enum DropPolicy {
    public enum Operation: Equatable, Sendable { case none, copy, move }

    public static func operation(sources: [URL], destination: URL, allowsCopy: Bool, allowsMove: Bool,
                                 sameVolume: Bool) -> Operation {
        guard !sources.isEmpty else { return .none }
        let dest = FileOperations.canonicalPath(destination)
        for src in sources.map(FileOperations.canonicalPath) where dest == src || dest.hasPrefix(src + "/") {
            return .none // into itself or one of its own subfolders
        }
        let sameFolder = sources.allSatisfy {
            FileOperations.canonicalPath($0.deletingLastPathComponent()) == dest
        }
        if sameVolume && allowsMove { return sameFolder ? .none : .move }
        if allowsCopy { return .copy }
        if allowsMove { return sameFolder ? .none : .move }
        return .none
    }
}
