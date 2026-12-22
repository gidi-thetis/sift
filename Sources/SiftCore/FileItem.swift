import Foundation
import UniformTypeIdentifiers

/// One entry in a listing. Immutable snapshot of the file's metadata at load time.
public struct FileItem: Hashable, Identifiable, Sendable {
    public let url: URL
    public let name: String
    /// Lowercased extension without the dot; "" for folders and files without one.
    public let ext: String
    /// True for real folders (packages such as .app are treated as files).
    public let isDirectory: Bool
    public let isPackage: Bool
    public let isHidden: Bool
    public let isSymlink: Bool
    public let isAlias: Bool
    /// Logical size in bytes; nil for folders and packages.
    public let size: Int64?
    public let modified: Date?
    public let created: Date?
    public let contentType: UTType?
    public let kind: FileKind
    public let typeDescription: String
    /// Parent folder relative to the browsed root (only non-empty in "include subfolders" mode).
    public let relativeDir: String

    public var id: URL { url }
    public var path: String { url.path }
    public var relativePath: String { relativeDir.isEmpty ? name : relativeDir + "/" + name }

    public init(url: URL, name: String, ext: String, isDirectory: Bool, isPackage: Bool, isHidden: Bool,
                isSymlink: Bool, isAlias: Bool, size: Int64?, modified: Date?, created: Date?,
                contentType: UTType?, kind: FileKind, typeDescription: String, relativeDir: String) {
        self.url = url
        self.name = name
        self.ext = ext
        self.isDirectory = isDirectory
        self.isPackage = isPackage
        self.isHidden = isHidden
        self.isSymlink = isSymlink
        self.isAlias = isAlias
        self.size = size
        self.modified = modified
        self.created = created
        self.contentType = contentType
        self.kind = kind
        self.typeDescription = typeDescription
        self.relativeDir = relativeDir
    }

    /// Convenience initializer for tests and synthetic items.
    public init(name: String, isDirectory: Bool = false, size: Int64? = nil, modified: Date? = nil,
                created: Date? = nil, relativeDir: String = "", isHidden: Bool = false) {
        let base = URL(fileURLWithPath: "/sift-test", isDirectory: true)
        let parent = relativeDir.isEmpty ? base : base.appendingPathComponent(relativeDir, isDirectory: true)
        let url = parent.appendingPathComponent(name, isDirectory: isDirectory)
        let ext = isDirectory ? "" : (name as NSString).pathExtension.lowercased()
        let type = isDirectory ? UTType.folder : (ext.isEmpty ? nil : UTType(filenameExtension: ext))
        self.init(url: url, name: name, ext: ext, isDirectory: isDirectory, isPackage: false,
                  isHidden: isHidden || name.hasPrefix("."), isSymlink: false, isAlias: false,
                  size: isDirectory ? nil : size, modified: modified, created: created, contentType: type,
                  kind: FileKind.classify(type: type, isDirectory: isDirectory),
                  typeDescription: isDirectory ? "Folder" : TypeDescriptions.describe(type: type, ext: ext),
                  relativeDir: relativeDir)
    }

    public static func == (lhs: FileItem, rhs: FileItem) -> Bool { lhs.url == rhs.url }
    public func hash(into hasher: inout Hasher) { hasher.combine(url) }
}

/// Human readable type names ("JPEG image"), cached per type.
public enum TypeDescriptions {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: String] = [:]

    public static func describe(type: UTType?, ext: String) -> String {
        let key = type.map { $0.isDynamic ? "ext:" + ext : $0.identifier } ?? "ext:" + ext
        lock.lock()
        if let hit = cache[key] { lock.unlock(); return hit }
        lock.unlock()
        var desc: String
        if let type, !type.isDynamic, let d = type.localizedDescription, !d.isEmpty {
            desc = d.prefix(1).uppercased() + d.dropFirst()
        } else {
            desc = ext.isEmpty ? "Document" : "\(ext.uppercased()) File"
        }
        if desc.isEmpty { desc = "Document" }
        lock.lock()
        cache[key] = desc
        lock.unlock()
        return desc
    }
}

/// Thread-safe cancellation flag for background loads.
public final class CancelToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    public init() {}
    public var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }
    public func cancel() {
        lock.lock(); cancelled = true; lock.unlock()
    }
}

public enum DirectoryLoader {
    public static let resourceKeys: [URLResourceKey] = [
        .nameKey, .isDirectoryKey, .isPackageKey, .isHiddenKey, .isSymbolicLinkKey, .isAliasFileKey,
        .fileSizeKey, .contentModificationDateKey, .creationDateKey, .contentTypeKey,
    ]
    private static let keySet = Set(resourceKeys)

    /// Lists one folder (hidden files included; filtering decides what is shown).
    public static func list(_ dir: URL) throws -> [FileItem] {
        let urls = try FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: resourceKeys, options: [])
        let spelling = PathSpelling(root: dir)
        return urls.compactMap { makeItem($0, spelling: spelling, relative: false) }
    }

    /// Walks a folder tree, reporting the cumulative list every ~0.4 s and once at the end.
    public static func enumerate(root: URL, includeHidden: Bool, limit: Int, token: CancelToken,
                                 report: ([FileItem], _ finished: Bool, _ truncated: Bool) -> Void) {
        var options: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
        if !includeHidden { options.insert(.skipsHiddenFiles) }
        guard let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: resourceKeys, options: options,
            errorHandler: { _, _ in true })
        else {
            report([], true, false)
            return
        }
        let spelling = PathSpelling(root: root)
        var all: [FileItem] = []
        var lastReport = Date()
        var truncated = false
        for case let url as URL in enumerator {
            if token.isCancelled { return }
            if let item = makeItem(url, spelling: spelling, relative: true) { all.append(item) }
            if all.count >= limit { truncated = true; break }
            if Date().timeIntervalSince(lastReport) > 0.4 {
                report(all, false, false)
                lastReport = Date()
            }
        }
        if token.isCancelled { return }
        report(all, true, truncated)
    }

    /// Canonical path via realpath(3) (unlike URL.resolvingSymlinksInPath it keeps /private).
    static func realPath(_ path: String) -> String {
        guard let p = realpath(path, nil) else { return path }
        defer { free(p) }
        return String(cString: p)
    }

    /// FileManager may hand back symlink-resolved paths (/private/var/… for a folder opened as /var/…).
    /// Items are re-spelled under the folder path as navigated, so URLs built from the current
    /// location (selection hints, paste and new-folder destinations) compare equal to listed items.
    struct PathSpelling {
        let shown: String
        let resolved: String

        init(root: URL) {
            var path = root.path
            while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
            shown = path
            resolved = DirectoryLoader.realPath(path)
        }

        func apply(_ url: URL) -> URL {
            let path = url.path
            guard resolved != shown, path == resolved || path.hasPrefix(resolved + "/") else { return url }
            return URL(fileURLWithPath: shown + path.dropFirst(resolved.count), isDirectory: url.hasDirectoryPath)
        }
    }

    static func makeItem(_ original: URL, spelling: PathSpelling, relative: Bool) -> FileItem? {
        guard let v = try? original.resourceValues(forKeys: keySet) else { return nil }
        let url = spelling.apply(original)
        let name = v.name ?? url.lastPathComponent
        let isSymlink = v.isSymbolicLink ?? false
        var isDir = v.isDirectory ?? false
        var isPackage = v.isPackage ?? false
        var type = v.contentType
        if isSymlink {
            let target = url.resolvingSymlinksInPath()
            if let tv = try? target.resourceValues(forKeys: [.isDirectoryKey, .contentTypeKey, .isPackageKey]) {
                isDir = tv.isDirectory ?? false
                isPackage = tv.isPackage ?? false
                type = tv.contentType ?? type
            }
        }
        let isAlias = !isSymlink && (v.isAliasFile ?? false)
        let folder = isDir && !isPackage
        let ext = folder ? "" : url.pathExtension.lowercased()
        let kind = FileKind.classify(type: type, isDirectory: folder)
        let desc = folder ? "Folder" : TypeDescriptions.describe(type: type, ext: ext)

        var rel = ""
        if relative {
            let parent = url.deletingLastPathComponent().path
            let prefix = spelling.shown == "/" ? "/" : spelling.shown + "/"
            if parent.hasPrefix(prefix) { rel = String(parent.dropFirst(prefix.count)) }
        }
        let size: Int64? = (isDir || isPackage) ? nil : v.fileSize.map(Int64.init)
        return FileItem(url: url, name: name, ext: ext, isDirectory: folder, isPackage: isPackage,
                        isHidden: v.isHidden ?? name.hasPrefix("."), isSymlink: isSymlink, isAlias: isAlias,
                        size: size, modified: v.contentModificationDate, created: v.creationDate,
                        contentType: type, kind: kind, typeDescription: desc, relativeDir: rel)
    }
}

/// Fires (debounced) when entries are added to/removed from a folder.
public final class DirectoryWatcher {
    private var source: DispatchSourceFileSystemObject?
    private var pending: DispatchWorkItem?

    public init?(url: URL, onChange: @escaping () -> Void) {
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .delete, .rename, .link], queue: .main)
        src.setEventHandler { [weak self] in
            self?.pending?.cancel()
            let work = DispatchWorkItem(block: onChange)
            self?.pending = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
        }
        src.setCancelHandler { close(fd) }
        src.resume()
        source = src
    }

    deinit {
        pending?.cancel()
        source?.cancel()
    }
}
