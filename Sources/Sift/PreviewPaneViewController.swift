import AppKit
import ImageIO
import Quartz
import SiftCore

/// Right-hand preview pane (Explorer's Alt+P): live Quick Look preview of the selection plus details.
final class PreviewPaneViewController: NSViewController {
    private var preview: QLPreviewView!
    private let titleLabel = NSTextField(wrappingLabelWithString: "")
    private let details = NSTextField(wrappingLabelWithString: "")
    private let placeholder = NSTextField(labelWithString: "Select a file to preview")
    private var pending: DispatchWorkItem?
    private var shownURL: URL?
    var isActive = true {
        didSet {
            if !isActive {
                preview.previewItem = nil
                shownURL = nil
            }
        }
    }

    override func loadView() {
        let root = NSView()
        preview = QLPreviewView(frame: .zero, style: .normal)
        preview.autostarts = false
        preview.shouldCloseWithWindow = true
        preview.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.maximumNumberOfLines = 3
        titleLabel.lineBreakMode = .byCharWrapping
        details.font = .systemFont(ofSize: 11)
        details.textColor = .secondaryLabelColor
        details.isSelectable = true
        placeholder.textColor = .tertiaryLabelColor
        placeholder.alignment = .center

        let info = NSStackView(views: [titleLabel, details])
        info.orientation = .vertical
        info.alignment = .leading
        info.spacing = 4
        info.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 12, right: 12)
        info.translatesAutoresizingMaskIntoConstraints = false
        placeholder.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(preview)
        root.addSubview(info)
        root.addSubview(placeholder)
        NSLayoutConstraint.activate([
            preview.topAnchor.constraint(equalTo: root.topAnchor, constant: 8),
            preview.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 8),
            preview.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -8),
            preview.bottomAnchor.constraint(equalTo: info.topAnchor),
            info.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            info.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            info.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            titleLabel.widthAnchor.constraint(equalTo: info.widthAnchor, constant: -24),
            details.widthAnchor.constraint(equalTo: info.widthAnchor, constant: -24),
            placeholder.centerXAnchor.constraint(equalTo: preview.centerXAnchor),
            placeholder.centerYAnchor.constraint(equalTo: preview.centerYAnchor),
            root.widthAnchor.constraint(greaterThanOrEqualToConstant: 200),
        ])
        view = root
        show([], model: nil)
    }

    /// Debounced so holding an arrow key stays fast.
    func show(_ items: [FileItem], model: BrowserModel?) {
        guard isActive else { return }
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.apply(items, model: model) }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.07, execute: work)
    }

    private func apply(_ items: [FileItem], model: BrowserModel?) {
        guard isViewLoaded else { return }
        if items.count == 1, let item = items.first {
            if shownURL != item.url {
                preview.previewItem = item.url as NSURL
                shownURL = item.url
            }
            preview.isHidden = false
            placeholder.isHidden = true
            titleLabel.stringValue = item.name
            details.stringValue = describe(item, recursive: model?.recursive ?? false)
            if item.kind == .image {
                loadDimensions(item)
            }
        } else {
            preview.previewItem = nil
            shownURL = nil
            preview.isHidden = items.isEmpty
            placeholder.isHidden = !items.isEmpty
            if items.isEmpty {
                titleLabel.stringValue = ""
                if let model {
                    details.stringValue = "\(Format.items(model.visibleItems.count)) in “\(model.location.lastPathComponent)”"
                } else {
                    details.stringValue = ""
                }
            } else {
                titleLabel.stringValue = "\(Format.items(items.count)) selected"
                let total = items.compactMap(\.size).reduce(0, +)
                let folders = items.filter(\.isDirectory).count
                var lines = ["Total size: \(Format.size(total))" + (folders > 0 ? " (plus \(folders) folder\(folders == 1 ? "" : "s"))" : "")]
                let kinds = Dictionary(grouping: items, by: \.kind).map { "\($0.value.count) \($0.key.title.lowercased())" }
                lines.append(kinds.sorted().joined(separator: ", "))
                details.stringValue = lines.joined(separator: "\n")
            }
        }
    }

    private func describe(_ item: FileItem, recursive: Bool) -> String {
        var lines: [String] = [item.typeDescription]
        if let size = item.size {
            lines.append("Size: \(Format.size(size)) (\(Format.count(Int(size))) bytes)")
        }
        if let m = item.modified { lines.append("Modified: \(Format.date(m))") }
        if let c = item.created { lines.append("Created: \(Format.date(c))") }
        if recursive, !item.relativeDir.isEmpty { lines.append("In: \(item.relativeDir)") }
        if item.isHidden { lines.append("Hidden") }
        return lines.joined(separator: "\n")
    }

    private func loadDimensions(_ item: FileItem) {
        let url = item.url
        DispatchQueue.global(qos: .utility).async {
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
                  let w = props[kCGImagePropertyPixelWidth] as? Int,
                  let h = props[kCGImagePropertyPixelHeight] as? Int else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.shownURL == url, !self.details.stringValue.contains("Dimensions") else { return }
                self.details.stringValue += "\nDimensions: \(w) × \(h)"
            }
        }
    }
}
