import Foundation
import Testing
@testable import SiftCore

/// A scratch folder that deletes itself.
final class TempDir {
    let url: URL

    init() throws {
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
        url = base.appendingPathComponent("sift-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    @discardableResult
    func file(_ path: String, _ text: String = "x") throws -> URL {
        let u = url.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: u)
        return u
    }

    @discardableResult
    func dir(_ path: String) throws -> URL {
        let u = url.appendingPathComponent(path, isDirectory: true)
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: url.appendingPathComponent(path).path)
    }

    func names(_ sub: String = "") -> [String] {
        let d = sub.isEmpty ? url : url.appendingPathComponent(sub)
        return ((try? FileManager.default.contentsOfDirectory(atPath: d.path)) ?? []).sorted()
    }
}

/// Uses a fake Trash folder inside a temp dir, so tests never touch the user's Trash
/// (except `realTrashRoundTrip`, which restores what it trashes).
@Suite(.serialized) struct FileOperationTests {
    let tmp: TempDir
    let trash: URL
    let undo = UndoManager()

    init() throws {
        tmp = try TempDir()
        let trash = tmp.url.appendingPathComponent(".FakeTrash", isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        self.trash = trash
        undo.groupsByEvent = false
        FileOperations.trashItem = { url in
            let dest = FileOperations.uniqueDestination(for: url.lastPathComponent, in: trash, suffix: " trashed")
            try FileManager.default.moveItem(at: url, to: dest)
            return dest
        }
    }

    /// Runs `body` as one undo group, like one user action.
    func action<T>(_ body: () throws -> T) rethrows -> T {
        undo.beginUndoGrouping()
        defer { undo.endUndoGrouping() }
        return try body()
    }

    // MARK: Naming

    @Test func uniqueDestinationSuffixes() throws {
        try tmp.file("a.txt")
        try tmp.file("README")
        try tmp.dir("Folder")
        #expect(FileOperations.uniqueDestination(for: "new.txt", in: tmp.url).lastPathComponent == "new.txt")
        #expect(FileOperations.uniqueDestination(for: "a.txt", in: tmp.url).lastPathComponent == "a copy.txt")
        try tmp.file("a copy.txt")
        #expect(FileOperations.uniqueDestination(for: "a.txt", in: tmp.url).lastPathComponent == "a copy 2.txt")
        #expect(FileOperations.uniqueDestination(for: "README", in: tmp.url).lastPathComponent == "README copy")
        #expect(FileOperations.uniqueDestination(for: "Folder", in: tmp.url).lastPathComponent == "Folder copy")
        let reserved: Set = [tmp.url.appendingPathComponent("a copy 2.txt").path]
        #expect(FileOperations.uniqueDestination(for: "a.txt", in: tmp.url, reserved: reserved)
            .lastPathComponent == "a copy 3.txt")
    }

    @Test func nameValidation() {
        #expect(FileOperations.validateName("ok name.txt") == nil)
        #expect(FileOperations.validateName("   ") != nil)
        #expect(FileOperations.validateName("a/b") != nil)
        #expect(FileOperations.validateName("..") != nil)
        #expect(FileOperations.validateName(String(repeating: "x", count: 300)) != nil)
    }

    // MARK: Rename

    @Test func renameWithUndoAndRedo() throws {
        let a = try tmp.file("a.txt", "hello")
        let b = try action { try FileOperations.rename(a, to: "b.txt", undo: undo) }
        #expect(b.lastPathComponent == "b.txt")
        #expect(tmp.names() == [".FakeTrash", "b.txt"])
        #expect(undo.undoActionName == "Rename")
        undo.undo()
        #expect(tmp.names() == [".FakeTrash", "a.txt"])
        undo.redo()
        #expect(tmp.names() == [".FakeTrash", "b.txt"])
        #expect(try String(contentsOf: b, encoding: .utf8) == "hello")
    }

    @Test func renameOntoExistingNameFailsAndKeepsBothFiles() throws {
        let a = try tmp.file("a.txt", "A")
        try tmp.file("b.txt", "B")
        #expect(throws: (any Error).self) { try FileOperations.rename(a, to: "b.txt", undo: undo) }
        #expect(try String(contentsOf: tmp.url.appendingPathComponent("b.txt"), encoding: .utf8) == "B")
        #expect(tmp.exists("a.txt"))
        #expect(!undo.canUndo)
    }

    @Test func caseOnlyRename() throws {
        let a = try tmp.file("photo.jpg")
        let renamed = try action { try FileOperations.rename(a, to: "Photo.JPG", undo: undo) }
        #expect(renamed.lastPathComponent == "Photo.JPG")
        #expect(tmp.names().contains("Photo.JPG"))
        #expect(!tmp.names().contains("photo.jpg"))
        undo.undo()
        #expect(tmp.names().contains("photo.jpg"))
    }

    @Test func renameRejectsInvalidNames() throws {
        let a = try tmp.file("a.txt")
        #expect(throws: (any Error).self) { try FileOperations.rename(a, to: "x/y", undo: undo) }
        #expect(throws: (any Error).self) { try FileOperations.rename(a, to: "  ", undo: undo) }
        #expect(tmp.exists("a.txt"))
    }

    @Test func renameTrimsWhitespace() throws {
        let a = try tmp.file("a.txt")
        let b = try FileOperations.rename(a, to: "  b.txt \n", undo: nil)
        #expect(b.lastPathComponent == "b.txt")
    }

    // MARK: Trash / new folder

    @Test func trashAndUndo() throws {
        let a = try tmp.file("a.txt")
        let b = try tmp.file("b.txt")
        let trashed = try action { try FileOperations.trash([a, b], undo: undo) }
        #expect(trashed.count == 2)
        #expect(tmp.names() == [".FakeTrash"])
        #expect(tmp.names(".FakeTrash") == ["a.txt", "b.txt"])
        #expect(undo.undoActionName == "Move to Trash")
        undo.undo()
        #expect(tmp.names() == [".FakeTrash", "a.txt", "b.txt"])
        #expect(tmp.names(".FakeTrash").isEmpty)
        undo.redo()
        #expect(tmp.names() == [".FakeTrash"])
    }

    @Test func undoReportsErrorWhenTrashWasEmptied() throws {
        let a = try tmp.file("a.txt")
        let trashed = try action { try FileOperations.trash([a], undo: undo) }
        try FileManager.default.removeItem(at: trashed[0]) // "Empty Trash"
        var reported: Error?
        FileOperations.onUndoError = { reported = $0 }
        defer { FileOperations.onUndoError = nil }
        undo.undo()
        #expect(reported != nil)
        #expect(!tmp.exists("a.txt"))
    }

    @Test func newFolderNamesAndUndo() throws {
        let first = try action { try FileOperations.newFolder(in: tmp.url, undo: undo) }
        let second = try action { try FileOperations.newFolder(in: tmp.url, undo: undo) }
        #expect(first.lastPathComponent == "New Folder")
        #expect(second.lastPathComponent == "New Folder 2")
        undo.undo()
        #expect(!tmp.exists("New Folder 2"))
        #expect(tmp.exists("New Folder"))
        #expect(tmp.names(".FakeTrash") == ["New Folder 2"])
    }

    /// The one test that uses the real Trash; undo takes the file back out again.
    @Test func realTrashRoundTrip() throws {
        FileOperations.trashItem = FileOperations.systemTrash
        let a = try tmp.file("sift-real-trash-test.txt", "keep me")
        let trashed = try action { try FileOperations.trash([a], undo: undo) }
        defer { for t in trashed { try? FileManager.default.removeItem(at: t) } }
        #expect(!tmp.exists("sift-real-trash-test.txt"))
        #expect(trashed.count == 1 && trashed[0].path.contains(".Trash"))
        undo.undo()
        #expect(try String(contentsOf: a, encoding: .utf8) == "keep me")
        #expect(!FileManager.default.fileExists(atPath: trashed[0].path))
    }

    // MARK: Copy / move

    func text(_ path: String) -> String? {
        try? String(contentsOf: tmp.url.appendingPathComponent(path), encoding: .utf8)
    }

    @Test func planMarksTakenNamesAsConflicts() throws {
        let a = try tmp.file("src/a.txt", "new")
        let b = try tmp.file("src/b.txt")
        let dest = try tmp.dir("dest")
        try tmp.file("dest/a.txt", "old")
        let plan = FileOperations.plan([a, b], into: dest, move: false)
        #expect(plan.map(\.destination.lastPathComponent) == ["a.txt", "b.txt"])
        #expect(plan.map(\.conflict) == [true, false])
        #expect(plan.allSatisfy { !$0.replace })
    }

    @Test func resolveAppliesEachChoice() throws {
        let dest = try tmp.dir("dest")
        let sources = try ["a.txt", "b.txt", "c.txt", "d.txt", "e.txt"].map { name in
            try tmp.file("dest/\(name)", "old")
            return try tmp.file("src/\(name)", "new")
        }
        let plan = FileOperations.plan(sources, into: dest, move: false)
        #expect(plan.allSatisfy { $0.conflict })
        let resolved = FileOperations.resolve(plan, choices: [0: .replace, 1: .keepBoth, 2: .skip, 4: .keepBoth])
        #expect(resolved.map(\.destination.lastPathComponent) == ["a.txt", "b (2).txt", "e (2).txt"])
        #expect(resolved.map(\.replace) == [true, false, false])
        #expect(resolved.allSatisfy { !$0.conflict })
    }

    @Test func sameNamesInOneBatchAreNumberedInOrder() throws {
        let a1 = try tmp.file("src/a.txt", "1")
        let a2 = try tmp.file("other/a.txt", "2")
        let dest = try tmp.dir("dest")
        let plan = FileOperations.plan([a1, a2], into: dest, move: false)
        #expect(plan.map(\.destination.lastPathComponent) == ["a.txt", "a (2).txt"])
        #expect(plan.map(\.conflict) == [false, false])

        try tmp.file("dest/a.txt", "existing")
        let clash = FileOperations.plan([a1, a2], into: dest, move: false)
        #expect(clash.map(\.conflict) == [true, false])
        let kept = FileOperations.resolve(clash, choices: [0: .keepBoth])
        #expect(kept.map(\.destination.lastPathComponent) == ["a (2).txt", "a (3).txt"])
        #expect(FileOperations.resolve(clash, choices: [0: .skip]).map(\.destination.lastPathComponent) == ["a (2).txt"])
        let (done, error) = FileOperations.execute(kept, move: false)
        #expect(error == nil && done.count == 2)
        #expect(tmp.names("dest") == ["a (2).txt", "a (3).txt", "a.txt"])
        #expect(text("dest/a.txt") == "existing" && text("dest/a (2).txt") == "1" && text("dest/a (3).txt") == "2")
    }

    @Test func numberedNames() throws {
        let dir = tmp.url
        #expect(FileOperations.numberedDestination(for: "a.txt", in: dir).lastPathComponent == "a (2).txt")
        try tmp.file("a (2).txt")
        #expect(FileOperations.numberedDestination(for: "a.txt", in: dir).lastPathComponent == "a (3).txt")
        #expect(FileOperations.numberedDestination(for: "a (2).txt", in: dir).lastPathComponent == "a (3).txt")
        #expect(FileOperations.numberedDestination(for: "a (9).txt", in: dir).lastPathComponent == "a (10).txt")
        #expect(FileOperations.numberedDestination(for: "README", in: dir).lastPathComponent == "README (2)")
        #expect(FileOperations.numberedDestination(for: ".hidden", in: dir).lastPathComponent == ".hidden (2)")
        #expect(FileOperations.numberedDestination(for: "v1.2", in: dir, keepsExtension: false).lastPathComponent == "v1.2 (2)")
        let reserved: Set = [dir.appendingPathComponent("B (2).TXT").path]
        #expect(FileOperations.numberedDestination(for: "b.txt", in: dir, reserved: reserved).lastPathComponent
            == "b (3).txt", "reserved names are compared ignoring case")
    }

    @Test func keepBothKeepsDotsInFolderNames() throws {
        let src = try tmp.dir("src/v1.2")
        try tmp.dir("dest/v1.2")
        let plan = FileOperations.plan([src], into: tmp.url.appendingPathComponent("dest"), move: false)
        let kept = FileOperations.resolve(plan, choices: [0: .keepBoth])
        #expect(kept.map(\.destination.lastPathComponent) == ["v1.2 (2)"])
    }

    @Test func replaceOnCopyTrashesTheOldItemAndUndoBringsItBack() throws {
        let a = try tmp.file("src/a.txt", "new")
        let dest = try tmp.dir("dest")
        try tmp.file("dest/a.txt", "old")
        let steps = FileOperations.resolve(FileOperations.plan([a], into: dest, move: false), choices: [0: .replace])
        let (done, error) = FileOperations.execute(steps, move: false)
        #expect(error == nil)
        #expect(text("dest/a.txt") == "new" && text("src/a.txt") == "new")
        #expect(done.first?.replaced?.deletingLastPathComponent().lastPathComponent == ".FakeTrash")
        #expect(try String(contentsOf: done[0].replaced!, encoding: .utf8) == "old")
        FileOperations.registerUndo(for: done, move: false, undo: undo)
        undo.undo()
        #expect(text("dest/a.txt") == "old")
        #expect(tmp.names("dest") == ["a.txt"] && text("src/a.txt") == "new")
    }

    @Test(arguments: [false, true]) func replaceOnMoveAndUndo(acrossVolumes: Bool) throws {
        let a = try tmp.file("src/a.txt", "new")
        let dest = try tmp.dir("dest")
        try tmp.file("dest/a.txt", "old")
        let steps = FileOperations.resolve(FileOperations.plan([a], into: dest, move: true), choices: [0: .replace])
        let job = TransferJob(steps, move: true)
        job.alwaysCopy = acrossVolumes
        let outcome = job.run()
        #expect(outcome.error == nil && !outcome.cancelled)
        #expect(text("dest/a.txt") == "new" && !tmp.exists("src/a.txt"))
        FileOperations.registerUndo(for: outcome.done, move: true, undo: undo)
        undo.undo()
        #expect(text("src/a.txt") == "new" && text("dest/a.txt") == "old")
        #expect(tmp.names(".FakeTrash").isEmpty)
        undo.redo()
        #expect(text("dest/a.txt") == "new" && !tmp.exists("src/a.txt"))
        #expect(tmp.names(".FakeTrash") == ["a.txt"])
    }

    @Test func anItemContainingTheSourceIsNotReplaced() throws {
        try tmp.file("pics/pics/one.jpg")
        let inner = tmp.url.appendingPathComponent("pics/pics")
        let plan = FileOperations.plan([inner], into: tmp.url, move: true)
        #expect(plan.count == 1 && plan[0].conflict && !plan[0].canReplace)
        let resolved = FileOperations.resolve(plan, choices: [0: .replace])
        #expect(resolved.map(\.destination.lastPathComponent) == ["pics (2)"] && !resolved[0].replace)
    }

    @Test func folderCannotGoIntoItself() throws {
        let sub = try tmp.dir("sub")
        let deeper = try tmp.dir("sub/deeper")
        let file = try tmp.file("b.txt")
        #expect(FileOperations.folderContaining(sub, among: [file, sub]) == sub)
        #expect(FileOperations.folderContaining(deeper, among: [sub]) == sub)
        #expect(FileOperations.folderContaining(tmp.url, among: [sub, file]) == nil)
    }

    @Test(arguments: [false, true]) func progressCountsItemsAndBytes(move: Bool) throws {
        try tmp.file("src/pics/one.jpg", String(repeating: "a", count: 1000))
        try tmp.file("src/pics/deeper/two.jpg", String(repeating: "b", count: 500))
        let c = try tmp.file("src/c.txt", String(repeating: "c", count: 250))
        let dest = try tmp.dir("dest")
        let job = TransferJob(FileOperations.plan([tmp.url.appendingPathComponent("src/pics"), c], into: dest, move: move),
                              move: move)
        job.alwaysCopy = true
        let outcome = job.run()
        #expect(outcome.error == nil && outcome.done.count == 2)
        let p = job.progress
        #expect(!p.preparing && p.totalItems == 2 && p.doneItems == 2)
        #expect(p.totalBytes == 1750 && p.doneBytes == 1750 && p.fraction == 1)
        #expect(tmp.names("dest") == ["c.txt", "pics"] && tmp.names("dest/pics/deeper") == ["two.jpg"])
        #expect(tmp.exists("src/c.txt") == !move && tmp.exists("src/pics") == !move)
    }

    /// Copying data (not cloning, as to another volume): progress climbs within each file and
    /// never runs ahead of the item.
    @Test func progressWithinFiles() throws {
        let mb = 1 << 20
        try Data(count: 6 * mb).write(to: try tmp.file("src/big.bin"))
        try Data(count: 3 * mb).write(to: try tmp.file("src/pics/one.bin"))
        try Data(count: 3 * mb).write(to: try tmp.file("src/pics/two.bin"))
        let dest = try tmp.dir("dest")
        let sources = [tmp.url.appendingPathComponent("src/big.bin"), tmp.url.appendingPathComponent("src/pics")]
        let job = TransferJob(FileOperations.plan(sources, into: dest, move: false), move: false)
        job.clones = false
        var reports: [Int64] = []
        job.didCopyBytes = { reports.append($0) }
        let outcome = job.run()
        #expect(outcome.error == nil && job.progress.doneBytes == Int64(12 * mb))
        #expect(reports == reports.sorted(), "progress went backwards: \(reports)")
        #expect(reports.contains { $0 > 0 && $0 < Int64(6 * mb) }, "no progress inside big.bin: \(reports)")
        #expect(reports.contains { $0 > Int64(6 * mb) && $0 < Int64(12 * mb) }, "no progress inside pics: \(reports)")
        #expect(reports.allSatisfy { $0 <= Int64(12 * mb) })
    }

    @Test func cancellingInsideAFileRemovesThePartialCopy() throws {
        try Data(count: 8 << 20).write(to: try tmp.file("src/big.bin"))
        let dest = try tmp.dir("dest")
        let job = TransferJob(FileOperations.plan([tmp.url.appendingPathComponent("src/big.bin")], into: dest, move: true),
                              move: true)
        job.clones = false
        job.alwaysCopy = true
        var reports = 0
        job.didCopyBytes = { bytes in
            reports += 1
            if bytes > 0 { job.cancel() }
        }
        let outcome = job.run()
        #expect(reports >= 1 && outcome.cancelled && outcome.done.isEmpty)
        #expect(tmp.names("dest").isEmpty && tmp.exists("src/big.bin"))
    }

    @Test func movesWithinAVolumeAreRenames() throws {
        try tmp.file("src/pics/one.jpg", "1")
        let dest = try tmp.dir("dest")
        let job = TransferJob(FileOperations.plan([tmp.url.appendingPathComponent("src/pics")], into: dest, move: true),
                              move: true)
        let outcome = job.run()
        #expect(outcome.error == nil && job.progress.totalBytes == 0 && job.progress.fraction == 1)
        #expect(tmp.names("dest/pics") == ["one.jpg"] && !tmp.exists("src/pics"))
    }

    @Test func cancellingBetweenItemsKeepsWhatIsDone() async throws {
        let files = try (1...4).map { try tmp.file("src/f\($0).txt") }
        let dest = try tmp.dir("dest")
        let job = TransferJob(FileOperations.plan(files, into: dest, move: false), move: false)
        job.delay = 0.5
        let run = Task.detached { job.run() }
        try await Task.sleep(for: .milliseconds(750))
        job.cancel()
        let outcome = await run.value
        #expect(outcome.cancelled && outcome.error == nil)
        #expect(outcome.done.map(\.destination.lastPathComponent) == ["f1.txt"])
        #expect(tmp.names("dest") == ["f1.txt"])
    }

    @Test(arguments: [false, true]) func cancellingInsideAFolderRemovesThePartialCopy(move: Bool) throws {
        for i in 1...6 { try tmp.file("src/pics/p\(i).jpg") }
        let pics = tmp.url.appendingPathComponent("src/pics")
        let dest = try tmp.dir("dest")
        let job = TransferJob(FileOperations.plan([pics], into: dest, move: move), move: move)
        job.alwaysCopy = true
        var seen = 0
        job.willCopyFile = { _ in
            seen += 1
            if seen == 3 { job.cancel() }
        }
        let outcome = job.run()
        #expect(outcome.cancelled && outcome.done.isEmpty && outcome.error == nil)
        #expect(tmp.names("dest").isEmpty, "partial copy left: \(tmp.names("dest"))")
        #expect(tmp.names("src/pics").count == 6)
    }

    @Test func aFailedCopyLeavesNothingBehind() throws {
        try tmp.file("src/pics/ok.jpg")
        let locked = try tmp.file("src/pics/zz-locked.jpg")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: locked.path) }
        let dest = try tmp.dir("dest")
        let (done, error) = FileOperations.execute(
            FileOperations.plan([tmp.url.appendingPathComponent("src/pics")], into: dest, move: false), move: false)
        #expect(done.isEmpty)
        let message = (error as NSError?)?.localizedDescription ?? ""
        #expect(message.contains("“pics” couldn’t be copied") && message.contains("zz-locked.jpg"), "\(message)")
        #expect(tmp.names("dest").isEmpty)
    }

    @Test func copyKeepsSymlinksAsLinks() throws {
        try tmp.dir("src")
        let link = tmp.url.appendingPathComponent("src/link")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "/etc")
        let dest = try tmp.dir("dest")
        let (_, error) = FileOperations.execute(FileOperations.plan([link], into: dest, move: false), move: false)
        #expect(error == nil)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: dest.appendingPathComponent("link").path) == "/etc")
    }

    @Test func copyRefusesToOverwriteWhatAppearedMeanwhile() throws {
        let a = try tmp.file("src/a.txt", "new")
        let dest = try tmp.dir("dest")
        let plan = FileOperations.plan([a], into: dest, move: false)
        try tmp.file("dest/a.txt", "arrived meanwhile")
        let (done, error) = FileOperations.execute(plan, move: false)
        #expect(done.isEmpty && (error as NSError?)?.localizedDescription == "An item named “a.txt” already exists in “dest”.")
        #expect(text("dest/a.txt") == "arrived meanwhile" && tmp.names("dest") == ["a.txt"])
    }

    @Test func pastingIntoSameFolderDuplicates() throws {
        let a = try tmp.file("a.txt")
        let plan = FileOperations.plan([a], into: tmp.url, move: false)
        #expect(plan.map(\.destination.lastPathComponent) == ["a copy.txt"])
    }

    @Test func movingIntoSameFolderDoesNothing() throws {
        let a = try tmp.file("a.txt")
        #expect(FileOperations.plan([a], into: tmp.url, move: true).isEmpty)
    }

    @Test func copyUndoTrashesTheCopies() throws {
        let a = try tmp.file("a.txt")
        let dest = try tmp.dir("dest")
        let (done, _) = FileOperations.execute(FileOperations.plan([a], into: dest, move: false), move: false)
        action { FileOperations.registerUndo(for: done, move: false, undo: undo) }
        #expect(undo.undoActionName == "Copy")
        undo.undo()
        #expect(tmp.names("dest").isEmpty)
        #expect(tmp.exists("a.txt"))
    }

    /// Transfers finish asynchronously, outside any event, so they must close their own undo step:
    /// paste twice, undo once, only the second copy goes. Also with manual grouping.
    @Test(arguments: [true, false]) func eachTransferIsItsOwnUndoStep(groupsByEvent: Bool) throws {
        let undo = UndoManager()
        undo.groupsByEvent = groupsByEvent
        let dir = try tmp.dir("dir")
        let a = try tmp.file("dir/a.txt")
        for _ in 0..<2 {
            let (done, _) = FileOperations.execute(FileOperations.plan([a], into: dir, move: false), move: false)
            FileOperations.registerUndo(for: done, move: false, undo: undo)
        }
        #expect(tmp.names("dir") == ["a copy 2.txt", "a copy.txt", "a.txt"])
        undo.undo()
        #expect(tmp.names("dir") == ["a copy.txt", "a.txt"])
        #expect(undo.canUndo)
        #expect(undo.groupsByEvent == groupsByEvent)
        undo.undo()
        #expect(tmp.names("dir") == ["a.txt"])
    }

    @Test func newFolderURLIsADirectoryURL() throws {
        let url = try FileOperations.newFolder(in: tmp.url, undo: nil)
        #expect(url.hasDirectoryPath)
    }

    @Test func moveFolderAndUndo() throws {
        try tmp.file("pics/one.jpg")
        let pics = tmp.url.appendingPathComponent("pics")
        let dest = try tmp.dir("archive")
        let (done, error) = FileOperations.execute(FileOperations.plan([pics], into: dest, move: true), move: true)
        #expect(error == nil)
        action { FileOperations.registerUndo(for: done, move: true, undo: undo) }
        #expect(tmp.names("archive/pics") == ["one.jpg"])
        #expect(!tmp.exists("pics"))
        undo.undo()
        #expect(tmp.names("pics") == ["one.jpg"])
        #expect(tmp.names("archive").isEmpty)
        undo.redo()
        #expect(tmp.names("archive") == ["pics"])
    }

    @Test func executeStopsAtFirstError() throws {
        let a = try tmp.file("a.txt")
        let missing = tmp.url.appendingPathComponent("missing.txt")
        let b = try tmp.file("b.txt")
        let dest = try tmp.dir("dest")
        let (done, error) = FileOperations.execute(FileOperations.plan([a, missing, b], into: dest, move: false),
                                                   move: false)
        #expect(error != nil)
        #expect(done.map(\.source) == [a])
        #expect(tmp.names("dest") == ["a.txt"])
        _ = b
    }

    @Test func sameVolume() throws {
        let a = try tmp.file("a.txt")
        #expect(FileOperations.sameVolume(a, tmp.url))
        #expect(!FileOperations.sameVolume(a, tmp.url.appendingPathComponent("does-not-exist")))
    }
}

@Suite struct DropPolicyTests {
    let folder = URL(fileURLWithPath: "/data/dest")
    let a = URL(fileURLWithPath: "/data/src/a.jpg")
    let b = URL(fileURLWithPath: "/data/src/b.jpg")

    func op(_ sources: [URL], _ dest: URL, copy: Bool = true, move: Bool = true, sameVolume: Bool = true)
        -> DropPolicy.Operation {
        DropPolicy.operation(sources: sources, destination: dest, allowsCopy: copy, allowsMove: move,
                             sameVolume: sameVolume)
    }

    @Test func plainDragMovesWithinAVolume() { #expect(op([a, b], folder) == .move) }
    @Test func plainDragCopiesAcrossVolumes() { #expect(op([a], folder, sameVolume: false) == .copy) }
    @Test func optionDragCopies() { #expect(op([a], folder, copy: true, move: false) == .copy) }
    @Test func commandDragMovesAcrossVolumes() { #expect(op([a], folder, copy: false, move: true, sameVolume: false) == .move) }
    @Test func droppingIntoOwnFolderIsANoOp() { #expect(op([a], URL(fileURLWithPath: "/data/src")) == .none) }
    @Test func optionDragIntoOwnFolderDuplicates() {
        #expect(op([a], URL(fileURLWithPath: "/data/src"), copy: true, move: false) == .copy)
    }
    @Test func folderCannotGoIntoItself() {
        let dir = URL(fileURLWithPath: "/data/src")
        #expect(op([dir], dir) == .none)
        #expect(op([dir], URL(fileURLWithPath: "/data/src/deeper/x")) == .none)
        #expect(op([dir], URL(fileURLWithPath: "/data/src2")) == .move) // prefix of the name only
    }
    @Test func nothingDragged() { #expect(op([], folder) == .none) }
    @Test func sourceForbidsEverything() { #expect(op([a], folder, copy: false, move: false) == .none) }
}

@Suite struct TransferRateTests {
    @Test func speedAndTimeLeft() {
        var rate = TransferRate(window: 3)
        rate.add(0, at: 10)
        #expect(rate.bytesPerSecond == nil)
        rate.add(500, at: 10.5)
        #expect(rate.bytesPerSecond == nil, "needs a second of samples")
        rate.add(1000, at: 11)
        #expect(rate.bytesPerSecond == 1000)
        #expect(rate.secondsRemaining(for: 5000) == 5)
        // Old samples fall out of the window: the speed follows the recent pace.
        rate.add(1000, at: 14)
        rate.add(1000, at: 15)
        #expect(rate.bytesPerSecond == 0 && rate.secondsRemaining(for: 10) == nil)
    }
}
