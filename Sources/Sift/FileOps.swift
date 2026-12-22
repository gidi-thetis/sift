import AppKit
import SiftCore

/// AppKit side of file operations: pasteboard, background transfers, error alerts.
/// The operations themselves live in `SiftCore.FileOperations`.
@MainActor
enum FileOps {
    /// The pasteboard used for Copy/Paste of files (UI tests swap in a private one).
    static var pasteboard: NSPasteboard = .general

    /// Copies or moves files into `dir` on a background queue, then registers undo.
    static func transfer(_ urls: [URL], to dir: URL, move: Bool, undo: UndoManager?,
                         completion: @escaping ([URL], Error?) -> Void) {
        let plan = FileOperations.plan(urls, into: dir, move: move)
        guard !plan.isEmpty else {
            completion([], nil)
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let (done, error) = FileOperations.execute(plan, move: move)
            DispatchQueue.main.async {
                FileOperations.registerUndo(for: done, move: move, undo: undo)
                completion(done.map(\.destination), error)
            }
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
