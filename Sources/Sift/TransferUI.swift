import AppKit
import SiftCore

// MARK: Name conflicts

/// Asks, for each item whose name is taken in the destination, whether to replace the item there,
/// keep both (the new one gets a numbered name) or skip it, one sheet after another.
/// "Apply to all" answers the rest the same way; Stop (Esc) cancels the whole transfer.
@MainActor
enum ConflictPrompt {
    typealias Transfer = FileOperations.Transfer

    static func ask(_ plan: [Transfer], move: Bool, window: NSWindow?,
                    completion: @escaping ([Int: FileOperations.ConflictChoice]?) -> Void) {
        let conflicts = plan.indices.filter { plan[$0].conflict }
        var choices: [Int: FileOperations.ConflictChoice] = [:]
        func ask(_ k: Int) {
            guard k < conflicts.count else {
                completion(choices)
                return
            }
            let i = conflicts[k]
            let (alert, answers) = makeAlert(for: plan[i], move: move, remaining: conflicts.count - k)
            present(alert, in: window) { response in
                let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
                guard answers.indices.contains(index), let choice = answers[index] else {
                    completion(nil) // Stop
                    return
                }
                if alert.suppressionButton?.state == .on {
                    for j in conflicts[k...] { choices[j] = choice }
                    completion(choices)
                    return
                }
                choices[i] = choice
                // Let this sheet finish closing before the next one opens.
                DispatchQueue.main.async { ask(k + 1) }
            }
        }
        ask(0)
    }

    /// The alert and, per button in order, what it chooses (nil: Stop).
    private static func makeAlert(for step: Transfer, move: Bool,
                                  remaining: Int) -> (NSAlert, [FileOperations.ConflictChoice?]) {
        let name = step.destination.lastPathComponent
        let folder = step.destination.deletingLastPathComponent().lastPathComponent
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "An item named “\(name)” already exists in “\(folder)”."
        alert.informativeText = step.canReplace
            ? "Do you want to replace it with the one you’re \(move ? "moving" : "copying")? "
                + "A replaced item goes to the Trash."
            : "It can’t be replaced, because it contains the item you’re moving."
        alert.accessoryView = details(existing: step.destination, incoming: step.source,
                                      labels: ["In “\(folder)”:", move ? "Moving:" : "Copying:"])

        var answers: [FileOperations.ConflictChoice?] = []
        alert.addButton(withTitle: "Keep Both")
        answers.append(.keepBoth)
        if step.canReplace {
            alert.addButton(withTitle: "Replace").hasDestructiveAction = true
            answers.append(.replace)
        }
        alert.addButton(withTitle: "Skip")
        answers.append(.skip)
        alert.addButton(withTitle: "Stop").keyEquivalent = "\u{1b}"
        answers.append(nil)
        if remaining > 1 {
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = "Apply to all \(remaining) conflicts"
        }
        return (alert, answers)
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true
        return f
    }()

    /// Size and date of both items, side by side, the newer one marked:
    ///
    ///     In “dest”:  7 bytes · Today at 14:25
    ///     Copying:    3 bytes · Today at 14:27 · newer
    private static func details(existing: URL, incoming: URL, labels: [String]) -> NSView {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        let values = [existing, incoming].map { try? $0.resourceValues(forKeys: keys) }
        let dates = values.map { $0?.contentModificationDate }
        var newer: Int?
        if let a = dates[0], let b = dates[1], abs(a.timeIntervalSince(b)) >= 1 { newer = a > b ? 0 : 1 }
        let rows: [[NSView]] = values.indices.map { i in
            var parts = [values[i]?.isDirectory == true
                ? "Folder"
                : ByteCountFormatter.string(fromByteCount: Int64(values[i]?.fileSize ?? 0), countStyle: .file)]
            if let date = dates[i] { parts.append(dateFormatter.string(from: date)) }
            if newer == i { parts.append("newer") }
            let label = NSTextField(labelWithString: labels[i])
            label.textColor = .secondaryLabelColor
            return [label, NSTextField(labelWithString: parts.joined(separator: " · "))]
        }
        let grid = NSGridView(views: rows)
        grid.rowSpacing = 3
        grid.columnSpacing = 6
        for case let field as NSTextField in rows.joined() { field.font = .systemFont(ofSize: NSFont.smallSystemFontSize) }
        grid.frame.size = grid.fittingSize
        return grid
    }

    private static func present(_ alert: NSAlert, in window: NSWindow?,
                                then handler: @escaping (NSApplication.ModalResponse) -> Void) {
        if let window {
            alert.beginSheetModal(for: window, completionHandler: handler)
        } else {
            handler(alert.runModal())
        }
    }
}

// MARK: Progress

/// Runs one copy or move on a background queue. If it takes longer than a moment, a small window
/// shows what is happening (item, count, bytes, speed, time left) with a Cancel button. It doesn't
/// take keyboard focus, so you can keep browsing meanwhile.
@MainActor
final class TransferController: NSObject, NSWindowDelegate {
    private(set) static var active: [TransferController] = []
    /// Called once the last running transfer has finished (quitting waits for this).
    static var whenAllFinished: (() -> Void)?
    /// Quick transfers finish without a window flashing up.
    static let showDelay: TimeInterval = 0.4

    let job: TransferJob
    private let move: Bool
    private weak var parent: NSWindow?
    private let undo: UndoManager?
    private let completion: ([URL], Error?) -> Void
    private let started = ProcessInfo.processInfo.systemUptime
    private var timer: Timer?
    private var rate = TransferRate()
    private(set) var panel: NSPanel?

    // Internal so UI tests can read them.
    let heading = NSTextField(labelWithString: "")
    let detail = NSTextField(labelWithString: "")
    let bar = NSProgressIndicator()
    let percent = NSTextField(labelWithString: "")
    let itemLabel = NSTextField(labelWithString: "")
    let countLabel = NSTextField(labelWithString: "")
    let speedLabel = NSTextField(labelWithString: "")
    private(set) lazy var cancelButton: NSButton = {
        let button = FirstMouseButton(title: "Cancel", target: self, action: #selector(cancel(_:)))
        button.keyEquivalent = "\u{1b}"
        return button
    }()

    static func start(_ steps: [FileOperations.Transfer], move: Bool, window: NSWindow?, undo: UndoManager?,
                      completion: @escaping ([URL], Error?) -> Void) {
        let controller = TransferController(job: TransferJob(steps, move: move), move: move, window: window,
                                            undo: undo, completion: completion)
        active.append(controller)
        controller.begin()
    }

    private init(job: TransferJob, move: Bool, window: NSWindow?, undo: UndoManager?,
                 completion: @escaping ([URL], Error?) -> Void) {
        self.job = job
        self.move = move
        parent = window
        self.undo = undo
        self.completion = completion
    }

    private func begin() {
        let job = job
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = job.run()
            DispatchQueue.main.async { self.finish(outcome) }
        }
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common) // keeps updating during menus and drags
        self.timer = timer
    }

    private func tick() {
        if panel == nil && ProcessInfo.processInfo.systemUptime - started >= Self.showDelay { showPanel() }
        if panel != nil { refresh() }
    }

    @objc func cancel(_ sender: Any?) {
        job.cancel()
        cancelButton.isEnabled = false
        refresh()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        cancel(sender) // like Explorer: closing the progress window cancels; it closes when the job stops
        return false
    }

    private func finish(_ outcome: TransferJob.Outcome) {
        timer?.invalidate()
        timer = nil
        panel?.close()
        panel = nil
        FileOperations.registerUndo(for: outcome.done, move: move, undo: undo)
        completion(outcome.done.map(\.destination), outcome.cancelled ? nil : outcome.error)
        Self.active.removeAll { $0 === self }
        if Self.active.isEmpty, let then = Self.whenAllFinished {
            Self.whenAllFinished = nil
            then()
        }
    }

    // MARK: Window

    private func showPanel() {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 160),
                            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        panel.title = move ? "Moving" : "Copying"
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.delegate = self
        panel.contentView = makeContent()
        panel.layoutIfNeeded()
        refresh()
        // Over the window it came from; several at once fan out.
        let others = Self.active.filter { $0 !== self && $0.panel != nil }.count
        let area = parent?.frame ?? NSScreen.main?.visibleFrame ?? .zero
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(x: area.midX - size.width / 2 + CGFloat(others) * 26,
                                     y: area.midY - size.height / 2 - CGFloat(others) * 26))
        panel.orderFront(nil)
        self.panel = panel
    }

    private func makeContent() -> NSView {
        let icon = NSImageView(image: NSImage(systemSymbolName: move ? "folder" : "doc.on.doc",
                                              accessibilityDescription: nil) ?? NSImage())
        icon.symbolConfiguration = .init(pointSize: 26, weight: .regular)
        icon.contentTintColor = .controlAccentColor
        icon.setContentHuggingPriority(.required, for: .horizontal)

        heading.font = .boldSystemFont(ofSize: 13)
        detail.textColor = .secondaryLabelColor
        countLabel.textColor = .secondaryLabelColor
        speedLabel.textColor = .secondaryLabelColor
        for label in [heading, detail, itemLabel, countLabel, speedLabel, percent] {
            label.lineBreakMode = .byTruncatingMiddle
            label.maximumNumberOfLines = 1
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        for label in [detail, itemLabel] { label.font = .systemFont(ofSize: 11) }
        for label in [countLabel, speedLabel, percent] { label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular) }
        percent.alignment = .right
        percent.setContentCompressionResistancePriority(.required, for: .horizontal)
        percent.widthAnchor.constraint(equalToConstant: 38).isActive = true

        bar.style = .bar
        bar.minValue = 0
        bar.maxValue = 1
        bar.isIndeterminate = true
        bar.startAnimation(nil)

        let titles = NSStackView(views: [heading, detail])
        titles.orientation = .vertical
        titles.alignment = .leading
        titles.spacing = 2
        let top = NSStackView(views: [icon, titles])
        top.alignment = .centerY
        top.spacing = 12
        let progress = NSStackView(views: [bar, percent])
        progress.spacing = 8
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let bottom = NSStackView(views: [speedLabel, spacer, cancelButton])
        bottom.alignment = .centerY

        let stack = NSStackView(views: [top, progress, itemLabel, countLabel, bottom])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.setCustomSpacing(14, after: top)
        stack.setCustomSpacing(10, after: countLabel)
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 20, bottom: 16, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        for row in [top, progress, bottom] { row.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true }
        stack.widthAnchor.constraint(equalToConstant: 460).isActive = true
        return stack
    }

    private static let bytes: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return f
    }()

    private static let duration: DateComponentsFormatter = {
        let f = DateComponentsFormatter()
        f.unitsStyle = .full
        f.maximumUnitCount = 1
        f.allowedUnits = [.hour, .minute, .second]
        return f
    }()

    private func refresh() {
        let p = job.progress
        let total = job.steps.count
        let verb = move ? "Moving" : "Copying"
        let destination = job.steps.first?.destination.deletingLastPathComponent().lastPathComponent ?? ""
        heading.stringValue = job.isCancelled
            ? "Cancelling…"
            : "\(verb) \(Self.count(total, "item")) to “\(destination)”"
        let parents = Set(job.steps.map { $0.source.deletingLastPathComponent().standardizedFileURL })
        detail.stringValue = parents.count == 1 ? "from “\(parents.first!.lastPathComponent)”" : "from \(parents.count) folders"

        if p.preparing {
            countLabel.stringValue = "Preparing…"
            itemLabel.stringValue = ""
            speedLabel.stringValue = ""
            percent.stringValue = ""
            return
        }
        if bar.isIndeterminate {
            bar.stopAnimation(nil)
            bar.isIndeterminate = false
        }
        bar.doubleValue = p.fraction
        percent.stringValue = "\(Int(p.fraction * 100))%"
        itemLabel.stringValue = p.current ?? ""
        var counts = "\(p.doneItems) of \(Self.count(p.totalItems, "item")) done"
        if p.totalBytes > 0 {
            counts += " · \(Self.bytes.string(fromByteCount: p.doneBytes)) of \(Self.bytes.string(fromByteCount: p.totalBytes))"
        }
        countLabel.stringValue = counts

        guard p.totalBytes > 0, !job.isCancelled else {
            speedLabel.stringValue = ""
            return
        }
        rate.add(p.doneBytes, at: ProcessInfo.processInfo.systemUptime)
        if let speed = rate.bytesPerSecond, let left = rate.secondsRemaining(for: p.totalBytes - p.doneBytes) {
            let time = left < 5 ? "A few seconds" : "About " + (Self.duration.string(from: left.rounded(.up)) ?? "")
            speedLabel.stringValue = "\(Self.bytes.string(fromByteCount: Int64(speed)))/s · \(time) remaining"
        } else {
            speedLabel.stringValue = "Estimating time remaining…"
        }
    }

    private static func count(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }
}

/// A button that works on the first click even when its window isn't key (the progress window
/// stays out of the way of the keyboard).
private final class FirstMouseButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
