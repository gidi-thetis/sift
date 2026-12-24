import AppKit
import SiftCore

/// AppKit side of file operations: pasteboard, background transfers, error alerts.
/// The operations themselves live in `SiftCore.FileOperations`.
@MainActor
enum FileOps {
    /// The pasteboard used for Copy/Paste of files (UI tests swap in a private one).
    static var pasteboard: NSPasteboard = .general

    /// Copies or moves files into `dir`: asks about names already taken there, then runs the
    /// transfer in the background with a progress window, and registers undo. `completion` gets
    /// the items that arrived (also after Cancel) and the error that stopped it, if any.
    static func transfer(_ urls: [URL], to dir: URL, move: Bool, window: NSWindow?, undo: UndoManager?,
                         completion: @escaping ([URL], Error?) -> Void) {
        if let folder = FileOperations.folderContaining(dir, among: urls) {
            completion([], NSError(domain: NSCocoaErrorDomain, code: NSFileWriteInvalidFileNameError, userInfo: [
                NSLocalizedDescriptionKey: "“\(folder.lastPathComponent)” can’t be \(move ? "moved" : "copied") into itself.",
            ]))
            return
        }
        let plan = FileOperations.plan(urls, into: dir, move: move)
        guard !plan.isEmpty else {
            completion([], nil)
            return
        }
        ConflictPrompt.ask(plan, move: move, window: window) { choices in
            guard let choices else { // Stop
                completion([], nil)
                return
            }
            let steps = FileOperations.resolve(plan, choices: choices)
            guard !steps.isEmpty else {
                completion([], nil)
                return
            }
            TransferController.start(steps, move: move, window: window, undo: undo, completion: completion)
        }
    }

    static func fileURLs(from pasteboard: NSPasteboard) -> [URL] {
        (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    static func present(_ error: Error, in window: NSWindow?) {
        let alert = NSAlert(error: error)
        if let window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }
}
