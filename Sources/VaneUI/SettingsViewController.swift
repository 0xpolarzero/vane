import AppKit
import CoreGraphics
import VaneCore

/// Pure AppKit Settings panel for configuring Vane's menu bar modules, display style,
/// adaptive sampling cadences, opt-in runaway process alert, and launch at login.
@MainActor
final class SettingsViewController: NSViewController {
    var onSettingsChanged: ((VaneSettings) -> Void)?
    var onLaunchAtLoginChanged: ((Bool) -> Void)?
    var onRequestQuit: (() -> Void)?

    private let topology: HardwareTopology
    private var settings: VaneSettings
    private var launchAtLoginEnabled: Bool
    private var isApplyingExternalUpdate: Bool = false

    private var scrollView: NSScrollView!
    private var documentStack: NSStackView!

    // Menu bar module switches
    private var cpuSwitch: NSSwitch!
    private var gpuSwitch: NSSwitch!
    private var memSwitch: NSSwitch!
    private var memModeControl: NSSegmentedControl!
    private var tempSwitch: NSSwitch!
    private var fanSwitch: NSSwitch!
    private var netSwitch: NSSwitch!
    private var batterySwitch: NSSwitch!

    // Display & Cadence
    private var styleControl: NSSegmentedControl!
    private var activeCadenceControl: NSSegmentedControl!
    private var idleCadenceControl: NSSegmentedControl!

    // Runaway Process Alert
    private var runawaySwitch: NSSwitch!
    private var runawayThresholdSlider: NSSlider!
    private var runawayThresholdValueLabel: NSTextField!
    private var runawayDurationControl: NSSegmentedControl!
    private let durationChoicesSeconds: [Int] = [60, 120, 300, 600]

    // General
    private var launchAtLoginSwitch: NSSwitch!

    init(topology: HardwareTopology, settings: VaneSettings, launchAtLoginEnabled: Bool) {
        self.topology = topology
        self.settings = settings
        self.launchAtLoginEnabled = launchAtLoginEnabled
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func loadView() {
        let root = NSView()
        root.translatesAutoresizingMaskIntoConstraints = false
        self.view = root

        scrollView = NSScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        root.addSubview(scrollView)

        let clipDoc = FlippedView()
        clipDoc.translatesAutoresizingMaskIntoConstraints = false

        documentStack = NSStackView()
        documentStack.orientation = .vertical
        documentStack.alignment = .leading
        documentStack.spacing = VaneTheme.cardSpacing
        documentStack.translatesAutoresizingMaskIntoConstraints = false
        clipDoc.addSubview(documentStack)

        scrollView.documentView = clipDoc

        let pad = VaneTheme.outerPadding
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: root.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            clipDoc.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),

            documentStack.topAnchor.constraint(equalTo: clipDoc.topAnchor, constant: pad),
            documentStack.leadingAnchor.constraint(equalTo: clipDoc.leadingAnchor, constant: pad),
            documentStack.trailingAnchor.constraint(equalTo: clipDoc.trailingAnchor, constant: -pad),
            documentStack.bottomAnchor.constraint(equalTo: clipDoc.bottomAnchor, constant: -pad)
        ])

        buildSections()
        apply(settings: settings, launchAtLoginEnabled: launchAtLoginEnabled)
    }

    // MARK: - Section Construction

    private func buildSections() {
        let cards = [
            buildMenuBarModulesCard(),
            buildDisplayAndCadenceCard(),
            buildRunawayAlertCard(),
            buildGeneralCard()
        ]
        for card in cards {
            documentStack.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: documentStack.widthAnchor).isActive = true
        }
    }

    private func buildMenuBarModulesCard() -> DashboardCardView {
        let card = DashboardCardView(
            title: "Menu Bar Modules",
            symbolName: "menubar.rectangle",
            accentColor: VaneTheme.cpuAccent
        )
        card.setRightSubtitle("Idle collects only enabled items")

        cpuSwitch = makeSwitch(action: #selector(handleSettingsControlChanged))
        gpuSwitch = makeSwitch(action: #selector(handleSettingsControlChanged))
        memSwitch = makeSwitch(action: #selector(handleSettingsControlChanged))
        tempSwitch = makeSwitch(action: #selector(handleSettingsControlChanged))
        fanSwitch = makeSwitch(action: #selector(handleSettingsControlChanged))
        netSwitch = makeSwitch(action: #selector(handleSettingsControlChanged))
        batterySwitch = makeSwitch(action: #selector(handleSettingsControlChanged))

        memModeControl = NSSegmentedControl(
            labels: MemoryDisplayMode.allCases.map(\.title),
            trackingMode: .selectOne,
            target: self,
            action: #selector(handleSettingsControlChanged)
        )
        memModeControl.controlSize = .mini
        memModeControl.segmentStyle = .rounded
        memModeControl.translatesAutoresizingMaskIntoConstraints = false

        let memTrailing = NSStackView(views: [memModeControl, memSwitch])
        memTrailing.orientation = .horizontal
        memTrailing.alignment = .centerY
        memTrailing.spacing = 6
        memTrailing.translatesAutoresizingMaskIntoConstraints = false

        let rows: [NSView] = [
            makeTwoColToggleRow(
                left: makeSettingRow(title: "CPU %", trailing: cpuSwitch),
                right: makeSettingRow(title: "GPU %", trailing: gpuSwitch)
            ),
            makeTwoColToggleRow(
                left: makeSettingRow(title: "Memory", trailing: memTrailing),
                right: makeSettingRow(title: "Temperature °C", trailing: tempSwitch)
            ),
            makeTwoColToggleRow(
                left: makeSettingRow(title: "Fan RPM", trailing: fanSwitch),
                right: makeSettingRow(title: "Network ↓/↑", trailing: netSwitch)
            ),
            makeTwoColToggleRow(
                left: makeSettingRow(title: "Battery %", trailing: batterySwitch),
                right: NSView()
            )
        ]

        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 7
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.contentView.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.contentView.topAnchor),
            stack.leadingAnchor.constraint(equalTo: card.contentView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: card.contentView.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: card.contentView.bottomAnchor)
        ])
        for row in rows {
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        return card
    }

    private func buildDisplayAndCadenceCard() -> DashboardCardView {
        let card = DashboardCardView(
            title: "Display Style & Sampling Cadence",
            symbolName: "gauge.with.dots.needle.33percent",
            accentColor: VaneTheme.gpuAccent
        )

        styleControl = NSSegmentedControl(
            labels: MenuBarDisplayStyle.allCases.map(\.title),
            trackingMode: .selectOne,
            target: self,
            action: #selector(handleSettingsControlChanged)
        )
        styleControl.controlSize = .small
        styleControl.segmentStyle = .rounded
        styleControl.translatesAutoresizingMaskIntoConstraints = false

        activeCadenceControl = NSSegmentedControl(
            labels: VaneSettings.allowedActiveCadences.map { "\($0)s" },
            trackingMode: .selectOne,
            target: self,
            action: #selector(handleSettingsControlChanged)
        )
        activeCadenceControl.controlSize = .small
        activeCadenceControl.segmentStyle = .rounded
        activeCadenceControl.translatesAutoresizingMaskIntoConstraints = false

        idleCadenceControl = NSSegmentedControl(
            labels: VaneSettings.allowedIdleCadences.map { "\($0)s" },
            trackingMode: .selectOne,
            target: self,
            action: #selector(handleSettingsControlChanged)
        )
        idleCadenceControl.controlSize = .small
        idleCadenceControl.segmentStyle = .rounded
        idleCadenceControl.translatesAutoresizingMaskIntoConstraints = false

        let row1 = makeSettingRow(title: "Menu Bar Style", trailing: styleControl)
        let row2 = makeSettingRow(title: "Panel Open Cadence", subtitle: "Live refresh while dashboard is visible", trailing: activeCadenceControl)
        let row3 = makeSettingRow(title: "Menu Bar Idle Cadence", subtitle: "3s default keeps wakeups ≤ 0.33/sec", trailing: idleCadenceControl)

        let stack = NSStackView(views: [row1, HairlineDividerView(), row2, row3])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.contentView.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.contentView.topAnchor),
            stack.leadingAnchor.constraint(equalTo: card.contentView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: card.contentView.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: card.contentView.bottomAnchor)
        ])
        for v in stack.arrangedSubviews {
            v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        return card
    }

    private func buildRunawayAlertCard() -> DashboardCardView {
        let card = DashboardCardView(
            title: "Runaway Process Alert",
            symbolName: "exclamationmark.triangle",
            accentColor: VaneTheme.warm
        )

        runawaySwitch = makeSwitch(action: #selector(handleSettingsControlChanged))

        runawayThresholdSlider = NSSlider(
            value: 90,
            minValue: 50,
            maxValue: 300,
            target: self,
            action: #selector(handleSettingsControlChanged)
        )
        runawayThresholdSlider.controlSize = .small
        runawayThresholdSlider.isContinuous = true
        runawayThresholdSlider.translatesAutoresizingMaskIntoConstraints = false
        runawayThresholdSlider.widthAnchor.constraint(equalToConstant: 136).isActive = true

        runawayThresholdValueLabel = VaneLabels.make("90%", font: VaneTheme.metricSmallFont, color: VaneTheme.primaryText, alignment: .right)
        runawayThresholdValueLabel.widthAnchor.constraint(equalToConstant: 40).isActive = true

        let sliderStack = NSStackView(views: [runawayThresholdSlider, runawayThresholdValueLabel])
        sliderStack.orientation = .horizontal
        sliderStack.alignment = .centerY
        sliderStack.spacing = 6
        sliderStack.translatesAutoresizingMaskIntoConstraints = false

        runawayDurationControl = NSSegmentedControl(
            labels: ["1m", "2m", "5m", "10m"],
            trackingMode: .selectOne,
            target: self,
            action: #selector(handleSettingsControlChanged)
        )
        runawayDurationControl.controlSize = .small
        runawayDurationControl.segmentStyle = .rounded
        runawayDurationControl.translatesAutoresizingMaskIntoConstraints = false

        let row1 = makeSettingRow(
            title: "Notify on Sustained High CPU",
            subtitle: "Opt-in; skips scanning whenever aggregate CPU is low",
            trailing: runawaySwitch
        )
        let row2 = makeSettingRow(title: "CPU Threshold", trailing: sliderStack)
        let row3 = makeSettingRow(title: "Sustained Duration", trailing: runawayDurationControl)

        let stack = NSStackView(views: [row1, row2, row3])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.contentView.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.contentView.topAnchor),
            stack.leadingAnchor.constraint(equalTo: card.contentView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: card.contentView.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: card.contentView.bottomAnchor)
        ])
        for v in stack.arrangedSubviews {
            v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        return card
    }

    private func buildGeneralCard() -> DashboardCardView {
        let card = DashboardCardView(
            title: "General & Hardware",
            symbolName: "macstudio",
            accentColor: VaneTheme.eCore
        )

        launchAtLoginSwitch = makeSwitch(action: #selector(handleLaunchAtLoginChanged))
        let loginRow = makeSettingRow(
            title: "Launch Vane at Login",
            subtitle: "Uses native macOS ServiceManagement login item",
            trailing: launchAtLoginSwitch
        )

        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let coreDetail: String
        if topology.performanceCoreCount > 0 && topology.efficiencyCoreCount > 0 {
            coreDetail = "\(topology.performanceCoreCount)P + \(topology.efficiencyCoreCount)E Cores"
        } else {
            coreDetail = "\(topology.totalCoreCount) Cores"
        }
        let gpuDetail = topology.gpuCoreCount > 0 ? " · \(topology.gpuCoreCount)-Core GPU" : ""
        let memDetail = VaneFormat.gigabytes(topology.totalMemoryBytes)
        let hwSummary = "\(topology.chipName) · \(coreDetail)\(gpuDetail) · \(memDetail)"

        let infoLabel = VaneLabels.make(
            "Vane \(version)  ·  \(topology.osVersionString)",
            font: VaneTheme.captionMediumFont,
            color: VaneTheme.secondaryText
        )
        let hwLabel = VaneLabels.make(hwSummary, font: VaneTheme.captionFont, color: VaneTheme.tertiaryText)

        let shortcutsLabel = VaneLabels.make(
            "⌘1–4 Tabs  ·  ⌘, Settings  ·  Esc Close  ·  ⌘Q Quit",
            font: VaneTheme.metricMicroFont,
            color: VaneTheme.tertiaryText
        )

        let quitBtn = NSButton(title: "Quit Vane", target: self, action: #selector(handleQuitClicked))
        quitBtn.bezelStyle = .rounded
        quitBtn.controlSize = .small
        quitBtn.contentTintColor = VaneTheme.alert
        quitBtn.translatesAutoresizingMaskIntoConstraints = false

        let footerSpacer = NSView()
        footerSpacer.translatesAutoresizingMaskIntoConstraints = false
        footerSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let footerRow = NSStackView(views: [shortcutsLabel, footerSpacer, quitBtn])
        footerRow.orientation = .horizontal
        footerRow.alignment = .centerY
        footerRow.spacing = 8
        footerRow.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [loginRow, HairlineDividerView(), infoLabel, hwLabel, footerRow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.contentView.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.contentView.topAnchor),
            stack.leadingAnchor.constraint(equalTo: card.contentView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: card.contentView.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: card.contentView.bottomAnchor)
        ])
        for v in stack.arrangedSubviews {
            v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        return card
    }

    // MARK: - State Sync

    func apply(settings newSettings: VaneSettings, launchAtLoginEnabled: Bool? = nil) {
        self.settings = newSettings
        if let login = launchAtLoginEnabled {
            self.launchAtLoginEnabled = login
        }
        guard isViewLoaded else { return }

        isApplyingExternalUpdate = true
        defer { isApplyingExternalUpdate = false }

        cpuSwitch.state = settings.showCPU ? .on : .off
        gpuSwitch.state = settings.showGPU ? .on : .off
        memSwitch.state = settings.showMemory ? .on : .off
        memModeControl.selectedSegment = MemoryDisplayMode.allCases.firstIndex(of: settings.memoryDisplayMode) ?? 0
        memModeControl.isEnabled = settings.showMemory
        tempSwitch.state = settings.showTemperature ? .on : .off
        fanSwitch.state = settings.showFanRPM ? .on : .off
        netSwitch.state = settings.showNetwork ? .on : .off
        batterySwitch.state = settings.showBattery ? .on : .off

        styleControl.selectedSegment = MenuBarDisplayStyle.allCases.firstIndex(of: settings.menuBarStyle) ?? 1
        activeCadenceControl.selectedSegment = VaneSettings.allowedActiveCadences.firstIndex(of: settings.activeCadenceSeconds) ?? 0
        idleCadenceControl.selectedSegment = VaneSettings.allowedIdleCadences.firstIndex(of: settings.idleCadenceSeconds) ?? 1

        runawaySwitch.state = settings.runawayAlertEnabled ? .on : .off
        let threshold = (settings.runawayCPUThreshold / 10.0).rounded() * 10.0
        runawayThresholdSlider.doubleValue = max(50, min(300, threshold))
        VaneLabels.set(runawayThresholdValueLabel, "\(Int(runawayThresholdSlider.doubleValue.rounded()))%")
        runawayThresholdSlider.isEnabled = settings.runawayAlertEnabled
        runawayThresholdValueLabel.textColor = settings.runawayAlertEnabled ? VaneTheme.primaryText : VaneTheme.tertiaryText

        let closestDurIdx = durationChoicesSeconds.enumerated().min(by: {
            abs($0.element - settings.runawayDurationSeconds) < abs($1.element - settings.runawayDurationSeconds)
        })?.offset ?? 1
        runawayDurationControl.selectedSegment = closestDurIdx
        runawayDurationControl.isEnabled = settings.runawayAlertEnabled

        launchAtLoginSwitch.state = self.launchAtLoginEnabled ? .on : .off
    }

    // MARK: - Control Handlers

    @objc private func handleSettingsControlChanged() {
        guard !isApplyingExternalUpdate else { return }

        settings.showCPU = (cpuSwitch.state == .on)
        settings.showGPU = (gpuSwitch.state == .on)
        settings.showMemory = (memSwitch.state == .on)
        let memIdx = max(0, min(MemoryDisplayMode.allCases.count - 1, memModeControl.selectedSegment))
        settings.memoryDisplayMode = MemoryDisplayMode.allCases[memIdx]
        memModeControl.isEnabled = settings.showMemory

        settings.showTemperature = (tempSwitch.state == .on)
        settings.showFanRPM = (fanSwitch.state == .on)
        settings.showNetwork = (netSwitch.state == .on)
        settings.showBattery = (batterySwitch.state == .on)

        let styleIdx = max(0, min(MenuBarDisplayStyle.allCases.count - 1, styleControl.selectedSegment))
        settings.menuBarStyle = MenuBarDisplayStyle.allCases[styleIdx]

        let activeIdx = max(0, min(VaneSettings.allowedActiveCadences.count - 1, activeCadenceControl.selectedSegment))
        settings.activeCadenceSeconds = VaneSettings.allowedActiveCadences[activeIdx]

        let idleIdx = max(0, min(VaneSettings.allowedIdleCadences.count - 1, idleCadenceControl.selectedSegment))
        settings.idleCadenceSeconds = VaneSettings.allowedIdleCadences[idleIdx]

        settings.runawayAlertEnabled = (runawaySwitch.state == .on)
        let steppedThreshold = (runawayThresholdSlider.doubleValue / 10.0).rounded() * 10.0
        settings.runawayCPUThreshold = steppedThreshold
        VaneLabels.set(runawayThresholdValueLabel, "\(Int(steppedThreshold))%")
        runawayThresholdSlider.isEnabled = settings.runawayAlertEnabled
        runawayThresholdValueLabel.textColor = settings.runawayAlertEnabled ? VaneTheme.primaryText : VaneTheme.tertiaryText

        let durIdx = max(0, min(durationChoicesSeconds.count - 1, runawayDurationControl.selectedSegment))
        settings.runawayDurationSeconds = durationChoicesSeconds[durIdx]
        runawayDurationControl.isEnabled = settings.runawayAlertEnabled

        onSettingsChanged?(settings)
    }

    @objc private func handleLaunchAtLoginChanged() {
        guard !isApplyingExternalUpdate else { return }
        let enabled = (launchAtLoginSwitch.state == .on)
        launchAtLoginEnabled = enabled
        settings.launchAtLogin = enabled
        onLaunchAtLoginChanged?(enabled)
        onSettingsChanged?(settings)
    }

    @objc private func handleQuitClicked() {
        onRequestQuit?()
    }

    // MARK: - Helpers

    private func makeSwitch(action: Selector) -> NSSwitch {
        let sw = NSSwitch()
        sw.controlSize = .small
        sw.target = self
        sw.action = action
        sw.translatesAutoresizingMaskIntoConstraints = false
        return sw
    }

    private func makeSettingRow(title: String, subtitle: String? = nil, trailing: NSView) -> NSView {
        let titleLbl = VaneLabels.make(title, font: VaneTheme.labelMediumFont, color: VaneTheme.primaryText)
        let leftView: NSView
        if let subtitle {
            let subLbl = VaneLabels.make(subtitle, font: VaneTheme.captionFont, color: VaneTheme.tertiaryText)
            let v = NSStackView(views: [titleLbl, subLbl])
            v.orientation = .vertical
            v.alignment = .leading
            v.spacing = 1
            v.translatesAutoresizingMaskIntoConstraints = false
            leftView = v
        } else {
            leftView = titleLbl
        }

        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let row = NSStackView(views: [leftView, spacer, trailing])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        return row
    }

    private func makeTwoColToggleRow(left: NSView, right: NSView) -> NSStackView {
        let row = NSStackView(views: [left, right])
        row.orientation = .horizontal
        row.distribution = .fillEqually
        row.alignment = .centerY
        row.spacing = 18
        row.translatesAutoresizingMaskIntoConstraints = false
        return row
    }
}
