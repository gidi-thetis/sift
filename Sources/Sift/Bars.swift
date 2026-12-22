import AppKit
import SiftCore

// MARK: - Address bar (breadcrumbs, click empty area or ⌘L to type a path)

final class BreadcrumbControl: NSPathControl {
    var onEmptyClick: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let cell = cell as? NSPathCell, cell.pathComponentCell(at: p, withFrame: bounds, in: self) == nil {
            onEmptyClick?()
            return
        }
        super.mouseDown(with: event)
    }
}

final class AddressBar: NSView, NSTextFieldDelegate {
    let pathControl = BreadcrumbControl()
    let field = NSTextField()
    var onNavigate: ((String) -> Void)?
    var onComponentClick: ((URL) -> Void)?

    var url: URL = URL(fileURLWithPath: "/") {
        didSet { pathControl.url = url }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.borderWidth = 1

        pathControl.pathStyle = .standard
        pathControl.isEditable = false
        pathControl.focusRingType = .none
        pathControl.backgroundColor = .clear
        pathControl.target = self
        pathControl.action = #selector(componentClicked(_:))
        pathControl.onEmptyClick = { [weak self] in self?.beginEditing() }
        pathControl.translatesAutoresizingMaskIntoConstraints = false
        pathControl.setContentHuggingPriority(.defaultLow, for: .horizontal)
        pathControl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: NSFont.systemFontSize)
        field.placeholderString = "Type a path (~ works), then Return"
        field.delegate = self
        field.isHidden = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.translatesAutoresizingMaskIntoConstraints = false

        addSubview(pathControl)
        addSubview(field)
        NSLayoutConstraint.activate([
            pathControl.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            pathControl.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            pathControl.centerYAnchor.constraint(equalTo: centerYAnchor),
            field.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            field.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            field.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 26),
        ])
        toolTip = "Click a folder to go there · click empty space or press ⌘L to type a path"
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        layer?.borderColor = NSColor.separatorColor.cgColor
    }

    override var wantsUpdateLayer: Bool { true }

    @objc private func componentClicked(_ sender: NSPathControl) {
        if let url = sender.clickedPathItem?.url { onComponentClick?(url) }
    }

    func beginEditing() {
        field.stringValue = (url.path as NSString).abbreviatingWithTildeInPath
        field.isHidden = false
        pathControl.isHidden = true
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    func endEditing() {
        field.isHidden = true
        pathControl.isHidden = false
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.insertNewline(_:)) {
            let text = field.stringValue
            endEditing()
            onNavigate?(text)
            return true
        }
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            endEditing()
            onNavigate?("")
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        endEditing()
    }
}

// MARK: - Navigation bar

final class NavigationBar: NSView {
    let back = NSButton()
    let forward = NSButton()
    let up = NSButton()
    let refresh = NSButton()
    let address = AddressBar()
    let modeControl = NSSegmentedControl(labels: PatternMode.allCases.map(\.title), trackingMode: .selectOne,
                                         target: nil, action: nil)
    let caseButton = NSButton()
    let search = NSSearchField()

    init(target: BrowserViewController) {
        super.init(frame: .zero)
        func configure(_ b: NSButton, _ symbol: String, _ tip: String, _ action: Selector) {
            b.image = NSImage.symbol(symbol, tip, size: 13, weight: .medium)
            b.bezelStyle = .toolbar
            b.isBordered = true
            b.showsBorderOnlyWhileMouseInside = true
            b.toolTip = tip
            b.target = target
            b.action = action
            b.setContentHuggingPriority(.required, for: .horizontal)
        }
        configure(back, "chevron.left", "Back (⌘[ or ⌥←)", #selector(BrowserViewController.goBack(_:)))
        configure(forward, "chevron.right", "Forward (⌘] or ⌥→)", #selector(BrowserViewController.goForward(_:)))
        configure(up, "arrow.up", "Up to parent folder (⌘↑ or Backspace)", #selector(BrowserViewController.goUp(_:)))
        configure(refresh, "arrow.clockwise", "Refresh (⌘R or F5)", #selector(BrowserViewController.refresh(_:)))

        modeControl.target = target
        modeControl.action = #selector(BrowserViewController.patternModeChanged(_:))
        modeControl.controlSize = .small
        modeControl.font = .systemFont(ofSize: 11)
        modeControl.toolTip = "How the filter box is interpreted"
        modeControl.setContentHuggingPriority(.required, for: .horizontal)

        caseButton.title = "Aa"
        caseButton.font = .systemFont(ofSize: 11, weight: .semibold)
        caseButton.setButtonType(.pushOnPushOff)
        caseButton.bezelStyle = .toolbar
        caseButton.controlSize = .small
        caseButton.toolTip = "Case sensitive"
        caseButton.target = target
        caseButton.action = #selector(BrowserViewController.caseSensitivityChanged(_:))

        search.placeholderString = "Filter: *.jpg;*.png  !thumb*"
        search.sendsSearchStringImmediately = true
        search.sendsWholeSearchString = false
        search.target = target
        search.action = #selector(BrowserViewController.searchChanged(_:))
        search.delegate = target
        search.toolTip = "Filter this folder by name (⌘F). Glob, regex or plain text — see the mode switch."
        search.translatesAutoresizingMaskIntoConstraints = false
        search.widthAnchor.constraint(equalToConstant: 260).isActive = true

        let stack = NSStackView(views: [back, forward, up, refresh, address, modeControl, caseButton, search])
        stack.orientation = .horizontal
        stack.spacing = 6
        stack.setCustomSpacing(10, after: refresh)
        stack.setCustomSpacing(10, after: address)
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false
        address.setContentHuggingPriority(.defaultLow, for: .horizontal)
        address.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            heightAnchor.constraint(equalToConstant: 40),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}

// MARK: - Filter chips

final class ChipView: NSView {
    var onOpen: (() -> Void)?
    var onClear: (() -> Void)?

    init(title: String, tooltip: String) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.borderWidth = 1

        let open = ClosureButton(title: title) { [weak self] in self?.onOpen?() }
        open.isBordered = false
        open.font = .systemFont(ofSize: 11, weight: .medium)
        open.contentTintColor = .controlAccentColor
        open.lineBreakMode = .byTruncatingTail
        open.toolTip = tooltip
        open.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        open.widthAnchor.constraint(lessThanOrEqualToConstant: 260).isActive = true

        let clear = ClosureButton(title: "", symbol: "xmark.circle.fill") { [weak self] in self?.onClear?() }
        clear.isBordered = false
        clear.contentTintColor = .secondaryLabelColor
        clear.toolTip = "Remove this filter"
        clear.image = NSImage.symbol("xmark.circle.fill", "Remove", size: 11)

        let stack = NSStackView(views: [open, clear])
        stack.spacing = 2
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 9, bottom: 0, right: 5)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            heightAnchor.constraint(equalToConstant: 22),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.12).cgColor
        layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.45).cgColor
    }
}

// MARK: - Filter bar

final class FilterBar: NSView {
    let filtersButton = NSButton()
    let subfoldersButton = NSButton()
    let chips = NSStackView()
    let countLabel = NSTextField(labelWithString: "")
    let clearButton = NSButton()
    let viewMode = NSSegmentedControl()
    let sizeSlider = NSSlider()
    let options = NSPopUpButton(frame: .zero, pullsDown: true)
    let previewButton = NSButton()

    init(target: BrowserViewController) {
        super.init(frame: .zero)

        filtersButton.title = "Filters"
        filtersButton.image = NSImage.symbol("line.3.horizontal.decrease.circle", "Filters", size: 13)
        filtersButton.imagePosition = .imageLeading
        filtersButton.bezelStyle = .toolbar
        filtersButton.toolTip = "Filter by name, extension, type, size or date (⇧⌘F)"
        filtersButton.target = target
        filtersButton.action = #selector(BrowserViewController.showFilters(_:))

        subfoldersButton.title = "Subfolders"
        subfoldersButton.image = NSImage.symbol("square.stack.3d.down.right", "Include subfolders", size: 12)
        subfoldersButton.imagePosition = .imageLeading
        subfoldersButton.setButtonType(.pushOnPushOff)
        subfoldersButton.bezelStyle = .toolbar
        subfoldersButton.toolTip = "Include everything below this folder (⇧⌘R)"
        subfoldersButton.target = target
        subfoldersButton.action = #selector(BrowserViewController.toggleSubfolders(_:))

        chips.orientation = .horizontal
        chips.spacing = 6
        chips.setHuggingPriority(.defaultLow, for: .horizontal)
        chips.setClippingResistancePriority(.defaultLow, for: .horizontal)

        countLabel.textColor = .secondaryLabelColor
        countLabel.font = .systemFont(ofSize: 11)
        countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        clearButton.title = "Clear"
        clearButton.bezelStyle = .toolbar
        clearButton.controlSize = .small
        clearButton.toolTip = "Clear all filters (⌥⌘K)"
        clearButton.target = target
        clearButton.action = #selector(BrowserViewController.clearAllFilters(_:))

        viewMode.segmentCount = 2
        viewMode.setImage(NSImage.symbol("square.grid.2x2", "Thumbnails"), forSegment: 0)
        viewMode.setImage(NSImage.symbol("list.bullet", "Details"), forSegment: 1)
        viewMode.setToolTip("Thumbnails (⌘1)", forSegment: 0)
        viewMode.setToolTip("Details (⌘2)", forSegment: 1)
        viewMode.trackingMode = .selectOne
        viewMode.target = target
        viewMode.action = #selector(BrowserViewController.viewModeChanged(_:))

        sizeSlider.minValue = 32
        sizeSlider.maxValue = 320
        sizeSlider.controlSize = .small
        sizeSlider.toolTip = "Thumbnail size (⌘+ / ⌘−)"
        sizeSlider.target = target
        sizeSlider.action = #selector(BrowserViewController.iconSizeChanged(_:))
        sizeSlider.widthAnchor.constraint(equalToConstant: 90).isActive = true

        options.bezelStyle = .toolbar
        options.toolTip = "View options"
        (options.cell as? NSPopUpButtonCell)?.arrowPosition = .arrowAtBottom

        previewButton.image = NSImage.symbol("sidebar.right", "Preview pane", size: 13)
        previewButton.setButtonType(.pushOnPushOff)
        previewButton.bezelStyle = .toolbar
        previewButton.toolTip = "Preview pane (⇧⌘P)"
        previewButton.target = target
        previewButton.action = #selector(BrowserViewController.togglePreviewPane(_:))

        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)

        let stack = NSStackView(views: [filtersButton, subfoldersButton, chips, spacer, countLabel, clearButton,
                                        viewMode, sizeSlider, options, previewButton])
        stack.orientation = .horizontal
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 10, bottom: 4, right: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            heightAnchor.constraint(equalToConstant: 34),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}

// MARK: - Status bar

final class StatusBar: NSView {
    let left = NSTextField(labelWithString: "")
    let right = NSTextField(labelWithString: "")
    let spinner = NSProgressIndicator()

    override init(frame: NSRect) {
        super.init(frame: frame)
        for label in [left, right] {
            label.font = .systemFont(ofSize: 11)
            label.textColor = .secondaryLabelColor
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let stack = NSStackView(views: [left, spacer, spinner, right])
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            heightAnchor.constraint(equalToConstant: 24),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}
