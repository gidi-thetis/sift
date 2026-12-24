import Foundation

/// File system operations (UI-free, so they can be unit tested). Undo/redo is registered on the
/// given UndoManager; call from the main thread except for `execute`, which may run anywhere.
public enum FileOperations {
    final class UndoTarget: NSObject {}
    static let undoTarget = UndoTarget()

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

    /// "name copy.ext", "name copy 2.ext", … — the first name not on disk and not in `reserved`
    /// (paths, compared ignoring case like the usual case-insensitive volumes).
    public static func uniqueDestination(for name: String, in dir: URL, suffix: String = " copy",
                                         reserved: Set<String> = []) -> URL {
        let reserved = Set(reserved.map { $0.lowercased() })
        func taken(_ url: URL) -> Bool { exists(url) || reserved.contains(url.path.lowercased()) }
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

    /// "name (2).ext", "name (3).ext", … — Explorer's "keep both" names: the first not on disk and
    /// not in `reserved`. "name (2).ext" counts on from 3. Plain folders keep dots in their names.
    public static func numberedDestination(for name: String, in dir: URL, reserved: Set<String> = [],
                                           keepsExtension: Bool = true) -> URL {
        let reserved = Set(reserved.map { $0.lowercased() })
        let ext = keepsExtension ? (name as NSString).pathExtension : ""
        var stem = ext.isEmpty ? name : (name as NSString).deletingPathExtension
        var n = 2
        if let match = stem.range(of: #" \(\d+\)$"#, options: .regularExpression),
           let current = Int(stem[match].dropFirst(2).dropLast()) {
            stem = String(stem[..<match.lowerBound])
            n = current + 1
        }
        while true {
            let candidate = dir.appendingPathComponent(ext.isEmpty ? "\(stem) (\(n))" : "\(stem) (\(n)).\(ext)")
            if !exists(candidate) && !reserved.contains(candidate.path.lowercased()) { return candidate }
            n += 1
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
    static func registerMove(from: URL, to: URL, undo: UndoManager?, name: String) {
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
