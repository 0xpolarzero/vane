import AppKit
import CoreGraphics
import VaneCore

/// High-efficiency pure AppKit process monitor view with live search, sorting,
/// reused `NSTableCellView`s, and safe Quit (`SIGTERM`) / Force Quit (`SIGKILL`) actions.
@MainActor
final class ProcessesViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    var onQueryChanged: ((ProcessSortKey, String) -> Void)?
    var onTerminateProcess: ((pid_t, Bool) -> Result<Void, ProcessTerminationError>)?

    private(set) var sortKey: ProcessSortKey = .cpu
    private(set) var filterText: String = ""

    private var rawProcesses: [ProcessSample] = []
    private var displayedProcesses: [ProcessSample] = []

    private var searchField: NSSearchField!
    private var sortControl: NSSegmentedControl!
    private var countBadge: PillBadgeView!
    private var tableContainer: NSView!
    private var scrollView: NSScrollView!
    private var tableView: NSTableView!
    private var emptyStateLabel: NSTextField!

    // Column identifiers
    private enum ColID {
        static let name = NSUserInterfaceItemIdentifier("proc.name")
        static let pid = NSUserInterfaceItemIdentifier("proc.pid")
        static let cpu = NSUserInterfaceItemIdentifier("proc.cpu")
        static let memory = NSUserInterfaceItemIdentifier("proc.memory")
        static let time = NSUserInterfaceItemIdentifier("proc.time")
        static let action = NSUserInterfaceItemIdentifier("proc.action")
    }

    init() {
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func loadView() {
        let root = LayerBackedEmptyView()
        self.view = root

        let pad = VaneTheme.outerPadding

        // Top toolbar: Search + Sort + Count badge
        searchField = NSSearchField()
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.controlSize = .small
        searchField.font = VaneTheme.labelFont
        searchField.placeholderString = "Filter processes or PID..."
        searchField.sendsSearchStringImmediately = true
        searchField.sendsWholeSearchString = false
        searchField.delegate = self

        sortControl = NSSegmentedControl(
            labels: ProcessSortKey.allCases.map(\.title),
            trackingMode: .selectOne,
            target: self,
            action: #selector(handleSortChanged)
        )
        sortControl.translatesAutoresizingMaskIntoConstraints = false
        sortControl.controlSize = .small
        sortControl.segmentStyle = .rounded
        sortControl.selectedSegment = sortKey.rawValue

        countBadge = PillBadgeView(text: "0 procs", tint: VaneTheme.cpuAccent)

        let toolbar = NSStackView(views: [searchField, sortControl, countBadge])
        toolbar.orientation = .horizontal
        toolbar.alignment = .centerY
        toolbar.spacing = 8
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(toolbar)

        // Elevated card container around table
        tableContainer = ProcessTableCardContainer()
        root.addSubview(tableContainer)

        scrollView = NSScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        tableContainer.addSubview(scrollView)

        tableView = NSTableView()
        tableView.backgroundColor = .clear
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.rowHeight = 26
        tableView.intercellSpacing = NSSize(width: 4, height: 0)
        tableView.style = .plain
        tableView.selectionHighlightStyle = .regular
        tableView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        tableView.allowsColumnReordering = false
        tableView.allowsMultipleSelection = false
        tableView.dataSource = self
        tableView.delegate = self

        addColumn(id: ColID.name, title: "Process", width: 178, minWidth: 110, alignment: .left)
        addColumn(id: ColID.pid, title: "PID", width: 48, minWidth: 44, alignment: .right)
        addColumn(id: ColID.cpu, title: "CPU", width: 58, minWidth: 52, alignment: .right)
        addColumn(id: ColID.memory, title: "Memory", width: 68, minWidth: 60, alignment: .right)
        addColumn(id: ColID.time, title: "CPU Time", width: 64, minWidth: 56, alignment: .right)
        addColumn(id: ColID.action, title: "", width: 56, minWidth: 54, alignment: .right)

        scrollView.documentView = tableView

        emptyStateLabel = VaneLabels.make(
            "Sampling active processes...",
            font: VaneTheme.labelFont,
            color: VaneTheme.tertiaryText,
            alignment: .center
        )
        tableContainer.addSubview(emptyStateLabel)

        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: root.topAnchor, constant: pad),
            toolbar.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: pad),
            toolbar.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -pad),
            toolbar.heightAnchor.constraint(equalToConstant: 26),

            searchField.widthAnchor.constraint(greaterThanOrEqualToConstant: 150),

            tableContainer.topAnchor.constraint(equalTo: toolbar.bottomAnchor, constant: 8),
            tableContainer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: pad),
            tableContainer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -pad),
            tableContainer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -pad),

            scrollView.topAnchor.constraint(equalTo: tableContainer.topAnchor, constant: 4),
            scrollView.leadingAnchor.constraint(equalTo: tableContainer.leadingAnchor, constant: 4),
            scrollView.trailingAnchor.constraint(equalTo: tableContainer.trailingAnchor, constant: -4),
            scrollView.bottomAnchor.constraint(equalTo: tableContainer.bottomAnchor, constant: -4),

            emptyStateLabel.centerXAnchor.constraint(equalTo: tableContainer.centerXAnchor),
            emptyStateLabel.centerYAnchor.constraint(equalTo: tableContainer.centerYAnchor)
        ])
    }

    private func addColumn(
        id: NSUserInterfaceItemIdentifier,
        title: String,
        width: CGFloat,
        minWidth: CGFloat,
        alignment: NSTextAlignment
    ) {
        let col = NSTableColumn(identifier: id)
        col.width = width
        col.minWidth = minWidth
        col.isEditable = false
        col.headerCell.title = title
        col.headerCell.alignment = alignment
        col.headerCell.font = VaneTheme.captionMediumFont
        tableView.addTableColumn(col)
    }

    // MARK: - Live Updates

    func updateProcesses(_ processes: [ProcessSample]) {
        rawProcesses = processes
        guard isViewLoaded else { return }
        rebuildDisplayedListAndReload()
    }

    private func rebuildDisplayedListAndReload() {
        let selectedPID: pid_t? = (tableView.selectedRow >= 0 && tableView.selectedRow < displayedProcesses.count)
            ? displayedProcesses[tableView.selectedRow].pid
            : nil
        let savedOrigin = scrollView.contentView.bounds.origin

        let query = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var filtered: [ProcessSample]
        if query.isEmpty {
            filtered = rawProcesses
        } else {
            filtered = rawProcesses.filter { proc in
                proc.name.lowercased().contains(query) || "\(proc.pid)".contains(query)
            }
        }

        switch sortKey {
        case .cpu:
            filtered.sort {
                if abs($0.cpuPercent - $1.cpuPercent) > 0.05 { return $0.cpuPercent > $1.cpuPercent }
                return $0.memoryBytes > $1.memoryBytes
            }
        case .memory:
            filtered.sort {
                if $0.memoryBytes != $1.memoryBytes { return $0.memoryBytes > $1.memoryBytes }
                return $0.cpuPercent > $1.cpuPercent
            }
        case .cpuTime:
            filtered.sort {
                if abs($0.cumulativeCPUTimeSeconds - $1.cumulativeCPUTimeSeconds) > 0.05 {
                    return $0.cumulativeCPUTimeSeconds > $1.cumulativeCPUTimeSeconds
                }
                return $0.cpuPercent > $1.cpuPercent
            }
        }

        displayedProcesses = filtered
        countBadge.update(text: "\(displayedProcesses.count) procs", tint: VaneTheme.cpuAccent)

        if displayedProcesses.isEmpty {
            emptyStateLabel.isHidden = false
            VaneLabels.set(
                emptyStateLabel,
                query.isEmpty ? "No processes reported yet" : "No processes matching \"\(filterText)\""
            )
        } else {
            emptyStateLabel.isHidden = true
        }

        tableView.reloadData()

        // Restore selection & scroll position seamlessly
        if let pid = selectedPID, let newRow = displayedProcesses.firstIndex(where: { $0.pid == pid }) {
            tableView.selectRowIndexes(IndexSet(integer: newRow), byExtendingSelection: false)
        }
        scrollView.contentView.scroll(to: savedOrigin)
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    // MARK: - Actions

    @objc private func handleSortChanged() {
        guard let key = ProcessSortKey(rawValue: sortControl.selectedSegment) else { return }
        sortKey = key
        onQueryChanged?(sortKey, filterText)
        rebuildDisplayedListAndReload()
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSSearchField else { return }
        filterText = field.stringValue
        onQueryChanged?(sortKey, filterText)
        rebuildDisplayedListAndReload()
    }

    private func requestTerminate(process: ProcessSample, force: Bool) {
        guard process.canTerminate else { return }

        if force {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Force Quit \"\(process.name)\"?"
            alert.informativeText = "PID \(process.pid) will be sent SIGKILL immediately. Any unsaved work in this process may be lost."
            alert.addButton(withTitle: "Force Quit")
            alert.addButton(withTitle: "Cancel")
            if let window = view.window {
                alert.beginSheetModal(for: window) { [weak self] response in
                    if response == .alertFirstButtonReturn {
                        Task { @MainActor in
                            self?.executeTermination(process: process, force: true)
                        }
                    }
                }
            } else if alert.runModal() == .alertFirstButtonReturn {
                executeTermination(process: process, force: true)
            }
        } else {
            executeTermination(process: process, force: false)
        }
    }

    private func executeTermination(process: ProcessSample, force: Bool) {
        guard let result = onTerminateProcess?(process.pid, force) else { return }
        if case .failure(let error) = result {
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = "Could Not Terminate \"\(process.name)\""
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: "OK")
            if let window = view.window {
                alert.beginSheetModal(for: window, completionHandler: nil)
            } else {
                alert.runModal()
            }
        }
    }

    // MARK: - NSTableViewDataSource & Delegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        displayedProcesses.count
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let id = NSUserInterfaceItemIdentifier("proc.row")
        let rowView = (tableView.makeView(withIdentifier: id, owner: self) as? ProcessTableRowView)
            ?? ProcessTableRowView(identifier: id)
        rowView.isAlternateRow = (row % 2 == 1)
        return rowView
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0, row < displayedProcesses.count, let colID = tableColumn?.identifier else { return nil }
        let proc = displayedProcesses[row]

        if colID == ColID.action {
            let cell = (tableView.makeView(withIdentifier: colID, owner: self) as? ProcessActionCellView)
                ?? ProcessActionCellView(identifier: colID)
            cell.configure(
                canTerminate: proc.canTerminate,
                onQuit: { [weak self] in self?.requestTerminate(process: proc, force: false) },
                onForceQuit: { [weak self] in self?.requestTerminate(process: proc, force: true) }
            )
            return cell
        }

        let cell = (tableView.makeView(withIdentifier: colID, owner: self) as? ProcessTextCellView)
            ?? ProcessTextCellView(identifier: colID)

        switch colID {
        case ColID.name:
            let displayName = proc.name.isEmpty ? "PID \(proc.pid)" : proc.name
            cell.configure(
                text: displayName,
                font: VaneTheme.labelMediumFont,
                color: proc.canTerminate ? VaneTheme.primaryText : VaneTheme.secondaryText,
                alignment: .left
            )
        case ColID.pid:
            cell.configure(
                text: "\(proc.pid)",
                font: VaneTheme.metricMicroFont,
                color: VaneTheme.tertiaryText,
                alignment: .right
            )
        case ColID.cpu:
            let cpuColor: NSColor
            if proc.cpuPercent >= 90.0 {
                cpuColor = VaneTheme.alert
            } else if proc.cpuPercent >= 40.0 {
                cpuColor = VaneTheme.warm
            } else if proc.cpuPercent >= 5.0 {
                cpuColor = VaneTheme.cpuAccent
            } else {
                cpuColor = VaneTheme.secondaryText
            }
            cell.configure(
                text: VaneFormat.percent(proc.cpuPercent, decimals: 1),
                font: VaneTheme.metricSmallFont,
                color: cpuColor,
                alignment: .right
            )
        case ColID.memory:
            cell.configure(
                text: VaneFormat.bytes(proc.memoryBytes),
                font: VaneTheme.metricSmallFont,
                color: VaneTheme.primaryText,
                alignment: .right
            )
        case ColID.time:
            cell.configure(
                text: VaneFormat.cpuTime(proc.cumulativeCPUTimeSeconds),
                font: VaneTheme.metricMicroFont,
                color: VaneTheme.secondaryText,
                alignment: .right
            )
        default:
            break
        }
        return cell
    }
}

// MARK: - Process Table Subviews

@MainActor
private final class ProcessTableCardContainer: NSView {
    override var wantsUpdateLayer: Bool { true }

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layer?.cornerRadius = VaneTheme.cardCornerRadius
        layer?.borderWidth = 0.75
        updateLayer()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func updateLayer() {
        layer?.backgroundColor = VaneTheme.resolvedCGColor(VaneTheme.cardBackground, for: effectiveAppearance)
        layer?.borderColor = VaneTheme.resolvedCGColor(VaneTheme.cardBorder, for: effectiveAppearance)
    }
}

@MainActor
private final class ProcessTableRowView: NSTableRowView {
    var isAlternateRow: Bool = false {
        didSet {
            if oldValue != isAlternateRow { needsDisplay = true }
        }
    }

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func drawBackground(in dirtyRect: NSRect) {
        guard isAlternateRow, !isSelected else { return }
        VaneTheme.rowHighlight.setFill()
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 0.5), xRadius: 5, yRadius: 5)
        path.fill()
    }
}

@MainActor
private final class ProcessTextCellView: NSTableCellView {
    private let label: NSTextField

    init(identifier: NSUserInterfaceItemIdentifier) {
        self.label = VaneLabels.make("", font: VaneTheme.labelFont, color: VaneTheme.primaryText)
        super.init(frame: .zero)
        self.identifier = identifier
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(text: String, font: NSFont, color: NSColor, alignment: NSTextAlignment) {
        VaneLabels.set(label, text)
        if label.font !== font { label.font = font }
        VaneLabels.setColor(label, color)
        if label.alignment != alignment { label.alignment = alignment }
    }
}

@MainActor
private final class ProcessActionCellView: NSTableCellView {
    private let quitButton: NSButton
    private let forceButton: NSButton
    private var onQuit: (() -> Void)?
    private var onForceQuit: (() -> Void)?

    init(identifier: NSUserInterfaceItemIdentifier) {
        self.quitButton = NSButton()
        self.forceButton = NSButton()
        super.init(frame: .zero)
        self.identifier = identifier

        let cfg = NSImage.SymbolConfiguration(pointSize: 11.5, weight: .medium)

        quitButton.translatesAutoresizingMaskIntoConstraints = false
        quitButton.isBordered = false
        quitButton.image = NSImage(systemSymbolName: "xmark.circle", accessibilityDescription: "Quit")?.withSymbolConfiguration(cfg)
        quitButton.contentTintColor = VaneTheme.secondaryText
        quitButton.target = self
        quitButton.action = #selector(handleQuit)

        forceButton.translatesAutoresizingMaskIntoConstraints = false
        forceButton.isBordered = false
        forceButton.image = NSImage(systemSymbolName: "bolt.slash.circle", accessibilityDescription: "Force Quit")?.withSymbolConfiguration(cfg)
        forceButton.contentTintColor = VaneTheme.alert
        forceButton.target = self
        forceButton.action = #selector(handleForce)

        addSubview(quitButton)
        addSubview(forceButton)

        NSLayoutConstraint.activate([
            forceButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            forceButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            forceButton.widthAnchor.constraint(equalToConstant: 20),
            forceButton.heightAnchor.constraint(equalToConstant: 20),

            quitButton.trailingAnchor.constraint(equalTo: forceButton.leadingAnchor, constant: -4),
            quitButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            quitButton.widthAnchor.constraint(equalToConstant: 20),
            quitButton.heightAnchor.constraint(equalToConstant: 20)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(canTerminate: Bool, onQuit: @escaping () -> Void, onForceQuit: @escaping () -> Void) {
        self.onQuit = onQuit
        self.onForceQuit = onForceQuit
        quitButton.isEnabled = canTerminate
        forceButton.isEnabled = canTerminate
        quitButton.alphaValue = canTerminate ? 0.92 : 0.22
        forceButton.alphaValue = canTerminate ? 0.92 : 0.22
        quitButton.toolTip = canTerminate ? "Quit process (SIGTERM)" : "Protected or non-user process"
        forceButton.toolTip = canTerminate ? "Force Quit process (SIGKILL)" : "Protected or non-user process"
    }

    @objc private func handleQuit() {
        onQuit?()
    }

    @objc private func handleForce() {
        onForceQuit?()
    }
}
