import Foundation

// MARK: Planning

extension FileOperations {
    public struct Transfer: Equatable, Sendable {
        public var source: URL
        public var destination: URL
        /// Another item already has this name in the destination folder: ask whether to replace
        /// it, keep both or skip this one (see `resolve`).
        public var conflict: Bool
        /// Replace the item at `destination`. It goes to the Trash, so undo can bring it back.
        public var replace: Bool
        /// Has the same name as an earlier item of the batch, so it got a numbered name
        /// (`resolve` numbers these again, in order, together with "keep both" answers).
        public var numbered: Bool

        public init(source: URL, destination: URL, conflict: Bool = false, replace: Bool = false,
                    numbered: Bool = false) {
            self.source = source
            self.destination = destination
            self.conflict = conflict
            self.replace = replace
            self.numbered = numbered
        }

        /// False when the item in the way contains the source (moving "Photos/Photos" up next to
        /// "Photos"): replacing it would throw away what is being moved.
        public var canReplace: Bool {
            !FileOperations.canonicalPath(source).hasPrefix(FileOperations.canonicalPath(destination) + "/")
        }
    }

    public enum ConflictChoice: Sendable {
        case replace, keepBoth, skip
    }

    /// Destinations for copying/moving `urls` into `dir`. Copying an item into its own folder
    /// makes "name copy"; moving it there is dropped (nothing to do). When another item already
    /// has the name, the step is marked `conflict`. Two items with the same name in one batch:
    /// the later ones get numbered names.
    public static func plan(_ urls: [URL], into dir: URL, move: Bool) -> [Transfer] {
        var plan: [Transfer] = []
        var reserved = Set<String>()
        let target = canonicalPath(dir)
        for src in urls {
            let name = src.lastPathComponent
            var dest = dir.appendingPathComponent(name)
            let sameFolder = canonicalPath(src.deletingLastPathComponent()) == target
            var conflict = false, numbered = false
            if sameFolder || (exists(dest) && isSameItem(src, dest)) {
                if move { continue }
                dest = uniqueDestination(for: name, in: dir, reserved: reserved)
            } else if reserved.contains(dest.path.lowercased()) {
                dest = numberedDestination(for: name, in: dir, reserved: reserved,
                                           keepsExtension: !isPlainFolder(src))
                numbered = true
            } else {
                conflict = exists(dest)
            }
            reserved.insert(dest.path.lowercased())
            plan.append(Transfer(source: src, destination: dest, conflict: conflict, numbered: numbered))
        }
        return plan
    }

    /// The plan with the user's answers applied: `choices[i]` answers the conflict at `plan[i]`.
    /// Unanswered conflicts are skipped; "Replace" for an item that can't be replaced keeps both.
    public static func resolve(_ plan: [Transfer], choices: [Int: ConflictChoice]) -> [Transfer] {
        enum Action { case keep, replace, number, skip }
        let actions: [Action] = plan.enumerated().map { i, step in
            if step.numbered { return .number }
            guard step.conflict else { return .keep }
            switch choices[i] {
            case .replace? where step.canReplace: return .replace
            case .replace?, .keepBoth?: return .number
            case .skip?, nil: return .skip
            }
        }
        // Names that stay as planned are taken; numbered names are handed out in order after them.
        var reserved = Set(zip(plan, actions).filter { $1 == .keep || $1 == .replace }.map { $0.0.destination.path })
        var resolved: [Transfer] = []
        for (step, action) in zip(plan, actions) {
            switch action {
            case .keep:
                resolved.append(step)
            case .replace:
                resolved.append(Transfer(source: step.source, destination: step.destination, replace: true))
            case .number:
                let dest = numberedDestination(for: step.source.lastPathComponent,
                                               in: step.destination.deletingLastPathComponent(),
                                               reserved: reserved, keepsExtension: !isPlainFolder(step.source))
                reserved.insert(dest.path)
                resolved.append(Transfer(source: step.source, destination: dest))
            case .skip:
                continue
            }
        }
        return resolved
    }

    /// The first of `urls` that `dir` is, or is inside of: a folder can't be copied into itself.
    public static func folderContaining(_ dir: URL, among urls: [URL]) -> URL? {
        let target = canonicalPath(dir)
        return urls.first {
            let src = canonicalPath($0)
            return target == src || target.hasPrefix(src + "/")
        }
    }

    /// Performs a plan on the calling thread, without progress: see `TransferJob` for that.
    public static func execute(_ plan: [Transfer], move: Bool) -> (done: [TransferJob.Done], error: Error?) {
        let outcome = TransferJob(plan, move: move).run()
        return (outcome.done, outcome.error)
    }

    /// Undo for a finished transfer: copies go to the Trash, moved items go back where they were,
    /// and items that were replaced come back from the Trash.
    public static func registerUndo(for done: [TransferJob.Done], move: Bool, undo: UndoManager?) {
        guard let undo, !done.isEmpty else { return }
        // Transfers finish asynchronously, outside the event that started them. Left to grouping
        // by event, the step would stay open until the next event and could swallow the next paste;
        // so make it a top-level group of its own.
        let groupsByEvent = undo.groupsByEvent
        if undo.groupingLevel == 0 { undo.groupsByEvent = false }
        defer { undo.groupsByEvent = groupsByEvent }
        undo.beginUndoGrouping()
        if move {
            // Undo runs these last-registered first: the moved item goes back, then the replaced
            // item returns to the spot it frees.
            for step in done {
                if let replaced = step.replaced {
                    registerMove(from: replaced, to: step.destination, undo: undo, name: "Move")
                }
                registerMove(from: step.destination, to: step.source, undo: undo, name: "Move")
            }
        } else {
            undo.registerUndo(withTarget: undoTarget) { _ in
                do {
                    try trash(done.map(\.destination), undo: nil)
                    for step in done {
                        if let replaced = step.replaced {
                            try FileManager.default.moveItem(at: replaced, to: step.destination)
                        }
                    }
                } catch {
                    onUndoError?(error)
                }
            }
        }
        undo.setActionName(move ? "Move" : "Copy")
        undo.endUndoGrouping()
    }

    static func isSameItem(_ a: URL, _ b: URL) -> Bool {
        var sa = stat(), sb = stat()
        return lstat(a.path, &sa) == 0 && lstat(b.path, &sb) == 0 && sa.st_dev == sb.st_dev && sa.st_ino == sb.st_ino
    }

    /// A folder that isn't a package: "v1.2" is a name, not "v1" with extension "2".
    static func isPlainFolder(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        return values?.isDirectory == true && values?.isPackage != true
    }
}

// MARK: Running

/// Copies or moves the steps of a plan, with progress, and can be cancelled from any thread.
/// Each item is copied under a temporary hidden name in the destination folder and renamed into
/// place when complete, so a cancelled or failed copy never leaves a half-written file under the
/// real name, and an item being replaced stays put until its replacement is ready.
public final class TransferJob: @unchecked Sendable {
    public struct Done: Equatable, Sendable {
        public let source: URL
        public let destination: URL
        /// Where the item it replaced went (in the Trash), so undo can put it back.
        public let replaced: URL?
    }

    public struct Progress: Equatable, Sendable {
        /// Still adding up sizes.
        public var preparing = true
        public var totalItems = 0
        public var doneItems = 0
        public var totalBytes: Int64 = 0
        public var doneBytes: Int64 = 0
        /// Name of the item being transferred.
        public var current: String?

        public init() {}

        /// 0…1, by bytes when there are bytes to copy, otherwise by items.
        public var fraction: Double {
            if totalBytes > 0 { return min(1, Double(doneBytes) / Double(totalBytes)) }
            return totalItems > 0 ? Double(doneItems) / Double(totalItems) : 0
        }
    }

    public struct Outcome: Sendable {
        public var done: [Done]
        public var error: Error?
        public var cancelled: Bool
    }

    /// Seconds to wait before each item, so UI tests can watch a transfer and cancel it.
    nonisolated(unsafe) public static var delayPerItem: TimeInterval = 0

    public let steps: [FileOperations.Transfer]
    public let move: Bool
    /// Move by copying and deleting even within a volume (tests the cross-volume path).
    var alwaysCopy = false
    /// Seconds to wait before each item (tests; defaults to `delayPerItem`).
    var delay = TransferJob.delayPerItem
    /// Called before each file is copied, with its path (tests).
    var willCopyFile: ((String) -> Void)?
    /// Called with the bytes done after each progress report while copying (tests).
    var didCopyBytes: ((Int64) -> Void)?
    /// Clone files where the volume can, instead of copying their data (tests turn it off to see
    /// progress within a file, as when copying to another volume).
    var clones = true

    private let lock = NSLock()
    private var state = Progress()
    private var cancelled = false

    // Used only on the thread running the job.
    private var itemBase: Int64 = 0
    private var itemSize: Int64 = 0
    private var finishedInItem: Int64 = 0
    private var copyFailure: (code: Int32, path: String)?

    public init(_ steps: [FileOperations.Transfer], move: Bool) {
        self.steps = steps
        self.move = move
    }

    public var progress: Progress { lock.withLock { state } }
    public var isCancelled: Bool { lock.withLock { cancelled } }

    /// Stops at the next chance. The item being copied is removed; finished items stay.
    public func cancel() { lock.withLock { cancelled = true } }

    private func update(_ change: (inout Progress) -> Void) { lock.withLock { change(&state) } }

    /// Runs the job on the calling thread; call it on a background queue.
    public func run() -> Outcome {
        var done: [Done] = []
        let copying = steps.map { step in
            !move || alwaysCopy || !Self.sameDevice(step.source, step.destination.deletingLastPathComponent())
        }
        var sizes = [Int64](repeating: 0, count: steps.count)
        for (i, step) in steps.enumerated() where copying[i] {
            sizes[i] = size(of: step.source)
            if isCancelled { return Outcome(done: done, error: nil, cancelled: true) }
        }
        update {
            $0.preparing = false
            $0.totalItems = steps.count
            $0.totalBytes = sizes.reduce(0, +)
        }
        for (i, step) in steps.enumerated() {
            update { $0.current = step.source.lastPathComponent }
            wait(delay)
            if isCancelled { return Outcome(done: done, error: nil, cancelled: true) }
            itemSize = sizes[i]
            do {
                let replaced = copying[i] ? try copyItem(step) : try renameItem(step)
                done.append(Done(source: step.source, destination: step.destination, replaced: replaced))
            } catch is CancellationError {
                return Outcome(done: done, error: nil, cancelled: true)
            } catch {
                return Outcome(done: done, error: error, cancelled: false)
            }
            itemBase += sizes[i]
            update {
                $0.doneItems = i + 1
                $0.doneBytes = itemBase
            }
        }
        update { $0.current = nil }
        return Outcome(done: done, error: nil, cancelled: false)
    }

    private func wait(_ seconds: TimeInterval) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end && !isCancelled { Thread.sleep(forTimeInterval: 0.02) }
    }

    // MARK: Steps

    /// A move within a volume: a rename, nothing to copy.
    private func renameItem(_ step: FileOperations.Transfer) throws -> URL? {
        let replaced = step.replace ? try moveAside(step.destination) : nil
        do {
            try Self.renameExclusive(step.source, to: step.destination)
            return replaced
        } catch {
            if let replaced { try? FileManager.default.moveItem(at: replaced, to: step.destination) }
            if (error as NSError).domain == NSPOSIXErrorDomain && (error as NSError).code == Int(EXDEV) {
                return try copyItem(step) // a volume boundary the device check didn't see
            }
            throw describe(error, step)
        }
    }

    private func copyItem(_ step: FileOperations.Transfer) throws -> URL? {
        let dir = step.destination.deletingLastPathComponent()
        let temp = dir.appendingPathComponent(".sift-partial-" + UUID().uuidString.prefix(8))
        try copyTree(step.source, to: temp)
        var replaced: URL?
        do {
            if step.replace { replaced = try moveAside(step.destination) }
            try Self.renameExclusive(temp, to: step.destination)
        } catch {
            if let replaced { try? FileManager.default.moveItem(at: replaced, to: step.destination) }
            try? FileManager.default.removeItem(at: temp)
            throw describe(error, step)
        }
        if move {
            do {
                try FileManager.default.removeItem(at: step.source)
            } catch {
                throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError, userInfo: [
                    NSLocalizedDescriptionKey: "“\(step.source.lastPathComponent)” was copied, but the original "
                        + "couldn’t be removed. \((error as NSError).localizedDescription)",
                    NSUnderlyingErrorKey: error,
                ])
            }
        }
        return replaced
    }

    /// Moves the item being replaced to the Trash; returns where it went.
    private func moveAside(_ url: URL) throws -> URL? {
        guard FileOperations.exists(url) else { return nil }
        return try FileOperations.trashItem(url)
    }

    // MARK: Copying with progress

    private func copyTree(_ src: URL, to dst: URL) throws {
        finishedInItem = 0
        copyFailure = nil
        let state = copyfile_state_alloc()
        defer { copyfile_state_free(state) }
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(copyCallback, to: UnsafeRawPointer.self))
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), Unmanaged.passUnretained(self).toOpaque())
        // Clone where the volume can (instant, no extra space), else copy; never follow links.
        let flags = COPYFILE_ALL | COPYFILE_RECURSIVE | COPYFILE_NOFOLLOW | COPYFILE_EXCL | (clones ? COPYFILE_CLONE : 0)
        let result = copyfile(src.path, dst.path, state, copyfile_flags_t(flags))
        let code = errno
        if result == 0 && copyFailure == nil { return }
        try? FileManager.default.removeItem(at: dst)
        if isCancelled { throw CancellationError() }
        let failure = copyFailure ?? (code, src.path)
        throw Self.posixError(failure.code, path: failure.path,
                              action: move ? "moved" : "copied", name: src.lastPathComponent)
    }

    /// copyfile's status callback (on the job's thread).
    fileprivate func copyEvent(what: Int32, stage: Int32, state: copyfile_state_t?, src: UnsafePointer<CChar>?) -> Int32 {
        if isCancelled { return COPYFILE_QUIT }
        switch stage {
        case COPYFILE_ERR:
            // Extended attributes some volumes can't store aren't worth failing the copy for.
            if what == COPYFILE_COPY_XATTR { return COPYFILE_CONTINUE }
            copyFailure = (errno, src.map { String(cString: $0) } ?? "")
            return COPYFILE_QUIT
        case COPYFILE_PROGRESS where what == COPYFILE_COPY_DATA:
            var copied: off_t = 0
            copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied)
            let bytes = itemBase + min(itemSize, finishedInItem + Int64(copied))
            update { $0.doneBytes = bytes }
            didCopyBytes?(bytes)
        case COPYFILE_START where what == COPYFILE_RECURSE_FILE:
            if let willCopyFile, let src { willCopyFile(String(cString: src)) }
            if isCancelled { return COPYFILE_QUIT }
        case COPYFILE_FINISH where what == COPYFILE_RECURSE_FILE:
            var st = stat()
            if let src, lstat(src, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG { finishedInItem += Int64(st.st_size) }
            let bytes = itemBase + min(itemSize, finishedInItem)
            update { $0.doneBytes = bytes }
            didCopyBytes?(bytes)
        default:
            break
        }
        return COPYFILE_CONTINUE
    }

    /// Bytes of regular files in an item (links count as nothing), stopping early if cancelled.
    private func size(of url: URL) -> Int64 {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return 0 }
        switch st.st_mode & S_IFMT {
        case S_IFREG: return Int64(st.st_size)
        case S_IFDIR: break
        default: return 0
        }
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        guard let walk = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys,
                                                        errorHandler: { _, _ in true }) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in walk {
            if isCancelled { break }
            if let values = try? file.resourceValues(forKeys: Set(keys)), values.isRegularFile == true {
                total += Int64(values.fileSize ?? 0)
            }
        }
        return total
    }

    // MARK: Helpers

    static func sameDevice(_ item: URL, _ folder: URL) -> Bool {
        var a = stat(), b = stat()
        return lstat(item.path, &a) == 0 && stat(folder.path, &b) == 0 && a.st_dev == b.st_dev
    }

    /// rename(2) that refuses to overwrite.
    static func renameExclusive(_ src: URL, to dst: URL) throws {
        if renamex_np(src.path, dst.path, UInt32(RENAME_EXCL)) == 0 { return }
        var code = errno
        if code == ENOTSUP || code == EINVAL { // file systems without RENAME_EXCL
            if FileOperations.exists(dst) {
                code = EEXIST
            } else if rename(src.path, dst.path) == 0 {
                return
            } else {
                code = errno
            }
        }
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: dst.path])
    }

    private func describe(_ error: Error, _ step: FileOperations.Transfer) -> Error {
        let ns = error as NSError
        guard ns.domain == NSPOSIXErrorDomain, ns.userInfo[NSLocalizedDescriptionKey] == nil else { return error }
        if ns.code == Int(EEXIST) {
            let folder = step.destination.deletingLastPathComponent().lastPathComponent
            return NSError(domain: NSPOSIXErrorDomain, code: ns.code, userInfo: [
                NSLocalizedDescriptionKey: "An item named “\(step.destination.lastPathComponent)” already exists in “\(folder)”.",
            ])
        }
        return Self.posixError(Int32(ns.code), path: step.source.path, action: move ? "moved" : "copied",
                               name: step.source.lastPathComponent)
    }

    static func posixError(_ code: Int32, path: String, action: String, name: String) -> NSError {
        let reason = String(cString: strerror(code))
        let inner = (path as NSString).lastPathComponent
        let which = inner.isEmpty || inner == name ? "" : " (at “\(inner)”)"
        return NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [
            NSLocalizedDescriptionKey: "“\(name)” couldn’t be \(action)\(which): \(reason).",
            NSFilePathErrorKey: path,
        ])
    }
}

private let copyCallback: copyfile_callback_t = { what, stage, state, src, _, context in
    guard let context else { return COPYFILE_CONTINUE }
    let job = Unmanaged<TransferJob>.fromOpaque(context).takeUnretainedValue()
    return job.copyEvent(what: what, stage: stage, state: state, src: src)
}

// MARK: Speed

/// Transfer speed over the last few seconds, and the time left at that speed.
public struct TransferRate: Sendable {
    private struct Sample: Sendable {
        let time: TimeInterval
        let bytes: Int64
    }

    public let window: TimeInterval
    private var samples: [Sample] = []

    public init(window: TimeInterval = 3) { self.window = window }

    public mutating func add(_ bytes: Int64, at time: TimeInterval) {
        samples.append(Sample(time: time, bytes: bytes))
        while samples.count > 2, let first = samples.first, time - first.time > window { samples.removeFirst() }
    }

    /// Nil until there is a second of samples.
    public var bytesPerSecond: Double? {
        guard let a = samples.first, let b = samples.last, b.time - a.time >= 1 else { return nil }
        return Double(b.bytes - a.bytes) / (b.time - a.time)
    }

    public func secondsRemaining(for bytes: Int64) -> TimeInterval? {
        guard let rate = bytesPerSecond, rate > 0 else { return nil }
        return Double(bytes) / rate
    }
}
