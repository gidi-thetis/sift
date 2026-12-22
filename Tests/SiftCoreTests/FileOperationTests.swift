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

    @Test func copyPlanAvoidsClashes() throws {
        let src = try tmp.dir("src")
        let other = try tmp.dir("other")
        let a1 = try tmp.file("src/a.txt", "1")
        let a2 = try tmp.file("other/a.txt", "2")
        let dest = try tmp.dir("dest")
        try tmp.file("dest/a.txt", "existing")
        let plan = FileOperations.plan([a1, a2], into: dest, move: false)
        #expect(plan.map(\.destination.lastPathComponent) == ["a copy.txt", "a copy 2.txt"])
        let (done, error) = FileOperations.execute(plan, move: false)
        #expect(error == nil && done.count == 2)
        #expect(tmp.names("dest") == ["a copy 2.txt", "a copy.txt", "a.txt"])
        #expect(tmp.names("src") == ["a.txt"] && tmp.names("other") == ["a.txt"])
        _ = (src, other)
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
        let a = try tmp.file("a.txt")
        let dest = try tmp.dir("dest")
        for _ in 0..<2 {
            let (done, _) = FileOperations.execute(FileOperations.plan([a], into: dest, move: false), move: false)
            FileOperations.registerUndo(for: done, move: false, undo: undo)
        }
        #expect(tmp.names("dest") == ["a copy.txt", "a.txt"])
        undo.undo()
        #expect(tmp.names("dest") == ["a.txt"])
        #expect(undo.canUndo)
        #expect(undo.groupsByEvent == groupsByEvent)
        undo.undo()
        #expect(tmp.names("dest").isEmpty)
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
