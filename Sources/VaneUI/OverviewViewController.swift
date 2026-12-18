import AppKit
import CoreGraphics
import QuartzCore
import VaneCore

/// Mole-caliber 2-column telemetry overview dashboard in 100% pure AppKit + CoreGraphics.
/// Updates every subview strictly in place on each tick with zero view tree teardown.
@MainActor
final class OverviewViewController: NSViewController {
    private let topology: HardwareTopology

    // Scroll container
    private var scrollView: NSScrollView!
    private var documentStack: NSStackView!

    // MARK: - CPU Card Controls
    private var cpuCard: DashboardCardView!
    private var cpuHeroLabel: NSTextField!
    private var cpuBreakdownLabel: NSTextField!
    private var cpuLoadLabel: NSTextField!
    private var cpuCoreView: CoreUsageView!
    private var cpuSparkline: SparklineView!

    // MARK: - GPU Card Controls
    private var gpuCard: DashboardCardView!
    private var gpuHeroLabel: NSTextField!
    private var gpuModelLabel: NSTextField!
    private var gpuRendererValue: NSTextField!
    private var gpuTilerValue: NSTextField!
    private var gpuInUseValue: NSTextField!
    private var gpuAllocLabel: NSTextField!
    private var gpuSparkline: SparklineView!

    // MARK: - Memory Card Controls
    private var memCard: DashboardCardView!
    private var memUsageLabel: NSTextField!
    private var memPercentLabel: NSTextField!
    private var memBar: SegmentedBarView!
    private var memAppLabel: NSTextField!
    private var memWiredLabel: NSTextField!
    private var memCompressedLabel: NSTextField!
    private var memCachedLabel: NSTextField!
    private var memSwapLabel: NSTextField!
    private var memFreeLabel: NSTextField!
    private var lastMemUsedText: String = ""
    private var lastMemTotalText: String = ""

    // MARK: - Disk Card Controls
    private var diskCard: DashboardCardView!
    private var diskUsageLabel: NSTextField!
    private var diskPercentLabel: NSTextField!
    private var diskBar: SegmentedBarView!
    private var diskAvailLabel: NSTextField!
    private var diskPurgeableLabel: NSTextField!
    private var diskReadRateLabel: NSTextField!
    private var diskReadIOPSLabel: NSTextField!
    private var diskWriteRateLabel: NSTextField!
    private var diskWriteIOPSLabel: NSTextField!
    private var lastDiskUsedText: String = ""
    private var lastDiskTotalText: String = ""

    // Pre-cached attributes for composite "Used / Total" headers (zero per-tick allocation when unchanged)
    private let usagePrimaryAttrs: [NSAttributedString.Key: Any] = [
        .font: VaneTheme.metricLargeFont,
        .foregroundColor: VaneTheme.primaryText
    ]
    private let usageSecondaryAttrs: [NSAttributedString.Key: Any] = [
        .font: VaneTheme.metricSmallFont,
        .foregroundColor: VaneTheme.tertiaryText
    ]

    // MARK: - Network Card Controls
    private var netCard: DashboardCardView!
    private var netInterfaceLabel: NSTextField!
    private var netIPLabel: NSTextField!
    private var netDownLabel: NSTextField!
    private var netUpLabel: NSTextField!
    private var netSparkline: SparklineView!
    private var netTotalsLabel: NSTextField!
    private var netWifiLabel: NSTextField!

    // MARK: - Fans & Thermals Card Controls
    private var thermalCard: DashboardCardView!
    private var fanRowsContainer: NSStackView!
    private var fanRowPool: [CompactMeterRow] = []
    private var fanlessLabel: NSTextField!
    private var thermalSensorRows: [CompactMeterRow] = []

    // MARK: - Battery & Power Strip
    private var batteryCard: DashboardCardView!
    private var batteryPercentLabel: NSTextField!
    private var batteryBar: SegmentedBarView!
    private var batteryPowerValue: NSTextField!
    private var batteryAdapterValue: NSTextField!
    private var batteryHealthValue: NSTextField!
    private var batteryMetaValue: NSTextField!
    private var batteryMetaTitle: NSTextField!

    // MARK: - Bluetooth Strip
    private var btCard: DashboardCardView!
    private var btGridStack: NSStackView!
    private var btEmptyLabel: NSTextField!
    private var btChipPool: [BluetoothChipView] = []
    private var lastBluetoothDevices: [BluetoothDeviceReading] = []

    // Reusable segments array to avoid per-tick allocations
    private var scratchSegments: [SegmentedBarView.Segment] = []

    init(topology: HardwareTopology) {
        self.topology = topology
        self.scratchSegments.reserveCapacity(5)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func loadView() {
        let root = LayerBackedEmptyView()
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

        buildCards()
    }

    // MARK: - Card Construction

    private func buildCards() {
        let row1 = makeTwoColumnRow(left: buildCPUCard(), right: buildGPUCard())
        let row2 = makeTwoColumnRow(left: buildMemoryCard(), right: buildDiskCard())
        let row3 = makeTwoColumnRow(left: buildNetworkCard(), right: buildThermalCard())
        let row4 = buildBatteryCard()
        let row5 = buildBluetoothCard()

        for row in [row1, row2, row3, row4, row5] {
            documentStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: documentStack.widthAnchor).isActive = true
        }
    }

    private func makeTwoColumnRow(left: NSView, right: NSView) -> NSStackView {
        let row = NSStackView(views: [left, right])
        row.orientation = .horizontal
        row.alignment = .top
        row.distribution = .fillEqually
        row.spacing = VaneTheme.cardSpacing
        row.translatesAutoresizingMaskIntoConstraints = false
        left.heightAnchor.constraint(equalTo: right.heightAnchor).isActive = true
        return row
    }

    // MARK: 1. CPU Card

    private func buildCPUCard() -> DashboardCardView {
        cpuCard = DashboardCardView(title: "CPU", symbolName: "cpu", accentColor: VaneTheme.cpuAccent, showsBadge: true)
        cpuCard.setBadge(text: "Nominal", tint: VaneTheme.nominal)

        cpuHeroLabel = VaneLabels.makeMetric("0.0%", font: VaneTheme.metricHeroFont, color: VaneTheme.primaryText, fixedWidth: 78)
        cpuLoadLabel = VaneLabels.makeMetric("0.00 · 0.00 · 0.00", font: VaneTheme.metricMicroFont, color: VaneTheme.secondaryText, alignment: .right, fixedWidth: 146)
        let loadTitle = VaneLabels.make("LOAD AVG (1·5·15M)", font: VaneTheme.metricMicroFont, color: VaneTheme.tertiaryText, alignment: .right)

        let rightStack = NSStackView(views: [loadTitle, cpuLoadLabel])
        rightStack.orientation = .vertical
        rightStack.alignment = .trailing
        rightStack.spacing = 2
        rightStack.translatesAutoresizingMaskIntoConstraints = false

        let topRow = makeSpaceBetweenRow(left: cpuHeroLabel, right: rightStack)

        cpuBreakdownLabel = VaneLabels.makeMetric("User 0.0%  ·  Sys 0.0%  ·  Idle 100%", font: VaneTheme.metricMicroFont, color: VaneTheme.secondaryText)

        cpuCoreView = CoreUsageView()
        cpuCoreView.heightAnchor.constraint(equalToConstant: 35).isActive = true

        cpuSparkline = SparklineView(primaryColor: VaneTheme.cpuAccent, fixedMax: 100.0)
        cpuSparkline.heightAnchor.constraint(equalToConstant: 38).isActive = true

        let vStack = NSStackView(views: [topRow, cpuBreakdownLabel, cpuCoreView, cpuSparkline])
        vStack.orientation = .vertical
        vStack.alignment = .leading
        vStack.spacing = 5
        vStack.translatesAutoresizingMaskIntoConstraints = false
        cpuCard.contentView.addSubview(vStack)

        NSLayoutConstraint.activate([
            vStack.topAnchor.constraint(equalTo: cpuCard.contentView.topAnchor),
            vStack.leadingAnchor.constraint(equalTo: cpuCard.contentView.leadingAnchor),
            vStack.trailingAnchor.constraint(equalTo: cpuCard.contentView.trailingAnchor),
            vStack.bottomAnchor.constraint(equalTo: cpuCard.contentView.bottomAnchor),

            topRow.widthAnchor.constraint(equalTo: vStack.widthAnchor),
            cpuBreakdownLabel.widthAnchor.constraint(equalTo: vStack.widthAnchor),
            cpuCoreView.widthAnchor.constraint(equalTo: vStack.widthAnchor),
            cpuSparkline.widthAnchor.constraint(equalTo: vStack.widthAnchor)
        ])
        return cpuCard
    }

    // MARK: 2. GPU Card

    private func buildGPUCard() -> DashboardCardView {
        gpuCard = DashboardCardView(title: "GPU", symbolName: "square.stack.3d.up", accentColor: VaneTheme.gpuAccent, showsBadge: false)
        let coreBadge = topology.gpuCoreCount > 0 ? "\(topology.gpuCoreCount)-Core" : topology.shortChipName
        gpuCard.setRightSubtitle(coreBadge)

        gpuHeroLabel = VaneLabels.makeMetric("0%", font: VaneTheme.metricHeroFont, color: VaneTheme.primaryText, fixedWidth: 66)
        gpuModelLabel = VaneLabels.makeMetric(topology.gpuName, font: VaneTheme.captionMediumFont, color: VaneTheme.tertiaryText, alignment: .right, fixedWidth: 156)

        let topRow = makeSpaceBetweenRow(left: gpuHeroLabel, right: gpuModelLabel)

        let (renCol, renVal) = makeMiniStatColumn(title: "RENDERER", value: "0%")
        let (tilCol, tilVal) = makeMiniStatColumn(title: "TILER", value: "0%")
        let (useCol, useVal) = makeMiniStatColumn(title: "IN USE", value: "0 MB")
        gpuRendererValue = renVal
        gpuTilerValue = tilVal
        gpuInUseValue = useVal

        let statsGrid = NSStackView(views: [renCol, tilCol, useCol])
        statsGrid.orientation = .horizontal
        statsGrid.distribution = .fillEqually
        statsGrid.alignment = .top
        statsGrid.spacing = 6
        statsGrid.translatesAutoresizingMaskIntoConstraints = false

        gpuAllocLabel = VaneLabels.makeMetric("Allocated: 0 MB", font: VaneTheme.metricMicroFont, color: VaneTheme.tertiaryText)

        let spacer = LayerBackedEmptyView()
        spacer.setContentHuggingPriority(.defaultLow, for: .vertical)

        gpuSparkline = SparklineView(primaryColor: VaneTheme.gpuAccent, fixedMax: 100.0)
        gpuSparkline.heightAnchor.constraint(equalToConstant: 38).isActive = true

        let vStack = NSStackView(views: [topRow, statsGrid, gpuAllocLabel, spacer, gpuSparkline])
        vStack.orientation = .vertical
        vStack.alignment = .leading
        vStack.spacing = 5
        vStack.translatesAutoresizingMaskIntoConstraints = false
        gpuCard.contentView.addSubview(vStack)

        NSLayoutConstraint.activate([
            vStack.topAnchor.constraint(equalTo: gpuCard.contentView.topAnchor),
            vStack.leadingAnchor.constraint(equalTo: gpuCard.contentView.leadingAnchor),
            vStack.trailingAnchor.constraint(equalTo: gpuCard.contentView.trailingAnchor),
            vStack.bottomAnchor.constraint(equalTo: gpuCard.contentView.bottomAnchor),

            topRow.widthAnchor.constraint(equalTo: vStack.widthAnchor),
            statsGrid.widthAnchor.constraint(equalTo: vStack.widthAnchor),
            gpuAllocLabel.widthAnchor.constraint(equalTo: vStack.widthAnchor),
            gpuSparkline.widthAnchor.constraint(equalTo: vStack.widthAnchor)
        ])
        return gpuCard
    }

    // MARK: 3. Memory Card

    private func buildMemoryCard() -> DashboardCardView {
        memCard = DashboardCardView(title: "Memory", symbolName: "memorychip", accentColor: VaneTheme.memApp, showsBadge: true)
        memCard.setBadge(text: "Normal", tint: VaneTheme.nominal)

        memUsageLabel = VaneLabels.makeMetric("0.0 GB", font: VaneTheme.metricLargeFont, color: VaneTheme.primaryText, fixedWidth: 184)
        memPercentLabel = VaneLabels.makeMetric("0%", font: VaneTheme.metricMediumFont, color: VaneTheme.memApp, alignment: .right, fixedWidth: 42)
        setCompositeUsage(memUsageLabel, used: "0.0 GB", total: VaneFormat.gigabytes(topology.totalMemoryBytes), lastUsed: &lastMemUsedText, lastTotal: &lastMemTotalText)

        let topRow = makeSpaceBetweenRow(left: memUsageLabel, right: memPercentLabel)

        memBar = SegmentedBarView(height: 8)

        let (appItem, appLbl) = makeLegendItem(dotColor: VaneTheme.memApp, text: "App 0G")
        let (wiredItem, wiredLbl) = makeLegendItem(dotColor: VaneTheme.memWired, text: "Wired 0G")
        let (compItem, compLbl) = makeLegendItem(dotColor: VaneTheme.memCompressed, text: "Comp 0G")
        let (cacheItem, cacheLbl) = makeLegendItem(dotColor: VaneTheme.memCached, text: "Cache 0G")
        memAppLabel = appLbl
        memWiredLabel = wiredLbl
        memCompressedLabel = compLbl
        memCachedLabel = cacheLbl

        let legendRow1 = NSStackView(views: [appItem, wiredItem])
        legendRow1.orientation = .horizontal
        legendRow1.distribution = .fillEqually
        legendRow1.spacing = 6
        legendRow1.translatesAutoresizingMaskIntoConstraints = false

        let legendRow2 = NSStackView(views: [compItem, cacheItem])
        legendRow2.orientation = .horizontal
        legendRow2.distribution = .fillEqually
        legendRow2.spacing = 6
        legendRow2.translatesAutoresizingMaskIntoConstraints = false

        memSwapLabel = VaneLabels.makeMetric("Swap: 0 B", font: VaneTheme.metricMicroFont, color: VaneTheme.tertiaryText, fixedWidth: 146)
        memFreeLabel = VaneLabels.makeMetric("Free: 0 GB", font: VaneTheme.metricMicroFont, color: VaneTheme.tertiaryText, alignment: .right, fixedWidth: 82)
        let footerRow = makeSpaceBetweenRow(left: memSwapLabel, right: memFreeLabel)

        let vStack = NSStackView(views: [topRow, memBar, legendRow1, legendRow2, footerRow])
        vStack.orientation = .vertical
        vStack.alignment = .leading
        vStack.spacing = 6
        vStack.translatesAutoresizingMaskIntoConstraints = false
        memCard.contentView.addSubview(vStack)

        NSLayoutConstraint.activate([
            vStack.topAnchor.constraint(equalTo: memCard.contentView.topAnchor),
            vStack.leadingAnchor.constraint(equalTo: memCard.contentView.leadingAnchor),
            vStack.trailingAnchor.constraint(equalTo: memCard.contentView.trailingAnchor),
            vStack.bottomAnchor.constraint(equalTo: memCard.contentView.bottomAnchor),

            topRow.widthAnchor.constraint(equalTo: vStack.widthAnchor),
            memBar.widthAnchor.constraint(equalTo: vStack.widthAnchor),
            legendRow1.widthAnchor.constraint(equalTo: vStack.widthAnchor),
            legendRow2.widthAnchor.constraint(equalTo: vStack.widthAnchor),
            footerRow.widthAnchor.constraint(equalTo: vStack.widthAnchor)
        ])
        return memCard
    }

    // MARK: 4. Storage / Disk Card

    private func buildDiskCard() -> DashboardCardView {
        diskCard = DashboardCardView(title: "Storage", symbolName: "internaldrive", accentColor: VaneTheme.diskUsed, showsBadge: false)

        diskUsageLabel = VaneLabels.makeMetric("0 GB", font: VaneTheme.metricLargeFont, color: VaneTheme.primaryText, fixedWidth: 184)
        diskPercentLabel = VaneLabels.makeMetric("0%", font: VaneTheme.metricMediumFont, color: VaneTheme.diskUsed, alignment: .right, fixedWidth: 42)
        setCompositeUsage(diskUsageLabel, used: "0 GB", total: "0 GB", lastUsed: &lastDiskUsedText, lastTotal: &lastDiskTotalText)

        let topRow = makeSpaceBetweenRow(left: diskUsageLabel, right: diskPercentLabel)

        diskBar = SegmentedBarView(height: 8)

        diskAvailLabel = VaneLabels.makeMetric("Avail: 0 GB", font: VaneTheme.metricMicroFont, color: VaneTheme.secondaryText, fixedWidth: 118)
        diskPurgeableLabel = VaneLabels.makeMetric("Purge: 0 GB", font: VaneTheme.metricMicroFont, color: VaneTheme.tertiaryText, alignment: .right, fixedWidth: 110)
        let capRow = makeSpaceBetweenRow(left: diskAvailLabel, right: diskPurgeableLabel)

        diskReadRateLabel = VaneLabels.makeMetric("↓ 0 B/s", font: VaneTheme.metricSmallFont, color: VaneTheme.netDown, fixedWidth: 112)
        diskReadIOPSLabel = VaneLabels.makeMetric("0 IOPS", font: VaneTheme.metricMicroFont, color: VaneTheme.tertiaryText, fixedWidth: 112)
        let readStack = NSStackView(views: [diskReadRateLabel, diskReadIOPSLabel])
        readStack.orientation = .vertical
        readStack.alignment = .leading
        readStack.spacing = 1
        readStack.translatesAutoresizingMaskIntoConstraints = false

        diskWriteRateLabel = VaneLabels.makeMetric("↑ 0 B/s", font: VaneTheme.metricSmallFont, color: VaneTheme.netUp, alignment: .right, fixedWidth: 112)
        diskWriteIOPSLabel = VaneLabels.makeMetric("0 IOPS", font: VaneTheme.metricMicroFont, color: VaneTheme.tertiaryText, alignment: .right, fixedWidth: 112)
        let writeStack = NSStackView(views: [diskWriteRateLabel, diskWriteIOPSLabel])
        writeStack.orientation = .vertical
        writeStack.alignment = .trailing
        writeStack.spacing = 1
        writeStack.translatesAutoresizingMaskIntoConstraints = false

        let ioRow = makeSpaceBetweenRow(left: readStack, right: writeStack)

        let vStack = NSStackView(views: [topRow, diskBar, capRow, ioRow])
        vStack.orientation = .vertical
        vStack.alignment = .leading
        vStack.spacing = 6
        vStack.translatesAutoresizingMaskIntoConstraints = false
        diskCard.contentView.addSubview(vStack)

        NSLayoutConstraint.activate([
            vStack.topAnchor.constraint(equalTo: diskCard.contentView.topAnchor),
            vStack.leadingAnchor.constraint(equalTo: diskCard.contentView.leadingAnchor),
            vStack.trailingAnchor.constraint(equalTo: diskCard.contentView.trailingAnchor),
            vStack.bottomAnchor.constraint(equalTo: diskCard.contentView.bottomAnchor),

            topRow.widthAnchor.constraint(equalTo: vStack.widthAnchor),
            diskBar.widthAnchor.constraint(equalTo: vStack.widthAnchor),
            capRow.widthAnchor.constraint(equalTo: vStack.widthAnchor),
            ioRow.widthAnchor.constraint(equalTo: vStack.widthAnchor)
        ])
        return diskCard
    }

    // MARK: 5. Network Card

    private func buildNetworkCard() -> DashboardCardView {
        netCard = DashboardCardView(title: "Network", symbolName: "network", accentColor: VaneTheme.netDown, showsBadge: false)

        netInterfaceLabel = VaneLabels.makeMetric("Detecting...", font: VaneTheme.captionMediumFont, color: VaneTheme.secondaryText, fixedWidth: 118)
        netIPLabel = VaneLabels.makeMetric("--", font: VaneTheme.metricMicroFont, color: VaneTheme.tertiaryText, alignment: .right, fixedWidth: 110)
        let ifaceRow = makeSpaceBetweenRow(left: netInterfaceLabel, right: netIPLabel)

        netDownLabel = VaneLabels.makeMetric("↓ 0 B/s", font: VaneTheme.metricMediumFont, color: VaneTheme.netDown, fixedWidth: 112)
        netUpLabel = VaneLabels.makeMetric("↑ 0 B/s", font: VaneTheme.metricMediumFont, color: VaneTheme.netUp, alignment: .right, fixedWidth: 112)
        let rateRow = makeSpaceBetweenRow(left: netDownLabel, right: netUpLabel)

        netSparkline = SparklineView(
            primaryColor: VaneTheme.netDown,
            secondaryColor: VaneTheme.netUp,
            fixedMax: nil
        )
        netSparkline.minAutoMax = 16_384.0
        netSparkline.autoScaleFormatter = { maxVal in
            VaneFormat.bytesPerSec(Double(maxVal))
        }
        netSparkline.heightAnchor.constraint(equalToConstant: 38).isActive = true

        netTotalsLabel = VaneLabels.makeMetric("Σ ↓0 B · ↑0 B", font: VaneTheme.metricMicroFont, color: VaneTheme.tertiaryText, fixedWidth: 126)
        netWifiLabel = VaneLabels.makeMetric("", font: VaneTheme.metricMicroFont, color: VaneTheme.tertiaryText, alignment: .right, fixedWidth: 102)
        let footerRow = makeSpaceBetweenRow(left: netTotalsLabel, right: netWifiLabel)

        let vStack = NSStackView(views: [ifaceRow, rateRow, netSparkline, footerRow])
        vStack.orientation = .vertical
        vStack.alignment = .leading
        vStack.spacing = 6
        vStack.translatesAutoresizingMaskIntoConstraints = false
        netCard.contentView.addSubview(vStack)

        NSLayoutConstraint.activate([
            vStack.topAnchor.constraint(equalTo: netCard.contentView.topAnchor),
            vStack.leadingAnchor.constraint(equalTo: netCard.contentView.leadingAnchor),
            vStack.trailingAnchor.constraint(equalTo: netCard.contentView.trailingAnchor),
            vStack.bottomAnchor.constraint(equalTo: netCard.contentView.bottomAnchor),

            ifaceRow.widthAnchor.constraint(equalTo: vStack.widthAnchor),
            rateRow.widthAnchor.constraint(equalTo: vStack.widthAnchor),
            netSparkline.widthAnchor.constraint(equalTo: vStack.widthAnchor),
            footerRow.widthAnchor.constraint(equalTo: vStack.widthAnchor)
        ])
        return netCard
    }

    // MARK: 6. Fans & Thermals Card

    private func buildThermalCard() -> DashboardCardView {
        thermalCard = DashboardCardView(title: "Fans & Thermals", symbolName: "thermometer.medium", accentColor: VaneTheme.warm, showsBadge: true)
        thermalCard.setBadge(text: "--°C", tint: VaneTheme.nominal)

        fanRowsContainer = NSStackView()
        fanRowsContainer.orientation = .vertical
        fanRowsContainer.alignment = .leading
        fanRowsContainer.spacing = 4
        fanRowsContainer.translatesAutoresizingMaskIntoConstraints = false

        fanlessLabel = VaneLabels.make("Passive Cooling · Fanless", font: VaneTheme.captionMediumFont, color: VaneTheme.tertiaryText)
        fanlessLabel.isHidden = true
        fanRowsContainer.addArrangedSubview(fanlessLabel)

        // Pre-allocate 2 fan rows (grow on demand if a Mac ever has >2 fans)
        for idx in 0..<2 {
            let row = CompactMeterRow(name: "Fan \(idx)", barWidth: 66)
            row.isHidden = true
            fanRowPool.append(row)
            fanRowsContainer.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: fanRowsContainer.widthAnchor).isActive = true
        }

        // Subtle divider between fans and key thermals
        let divider = HairlineDividerView()

        // Top 4 thermal sensor rows (CPU, GPU, SoC, SSD/Batt)
        let sensorStack = NSStackView()
        sensorStack.orientation = .vertical
        sensorStack.alignment = .leading
        sensorStack.spacing = 4
        sensorStack.translatesAutoresizingMaskIntoConstraints = false

        for placeholder in ["CPU", "GPU", "SoC", "SSD"] {
            let row = CompactMeterRow(name: placeholder, barWidth: 66)
            thermalSensorRows.append(row)
            sensorStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: sensorStack.widthAnchor).isActive = true
        }

        let vStack = NSStackView(views: [fanRowsContainer, divider, sensorStack])
        vStack.orientation = .vertical
        vStack.alignment = .leading
        vStack.spacing = 6
        vStack.translatesAutoresizingMaskIntoConstraints = false
        thermalCard.contentView.addSubview(vStack)

        NSLayoutConstraint.activate([
            vStack.topAnchor.constraint(equalTo: thermalCard.contentView.topAnchor),
            vStack.leadingAnchor.constraint(equalTo: thermalCard.contentView.leadingAnchor),
            vStack.trailingAnchor.constraint(equalTo: thermalCard.contentView.trailingAnchor),
            vStack.bottomAnchor.constraint(equalTo: thermalCard.contentView.bottomAnchor),

            fanRowsContainer.widthAnchor.constraint(equalTo: vStack.widthAnchor),
            divider.widthAnchor.constraint(equalTo: vStack.widthAnchor),
            sensorStack.widthAnchor.constraint(equalTo: vStack.widthAnchor)
        ])
        return thermalCard
    }

    // MARK: 7. Battery & Power Strip

    private func buildBatteryCard() -> DashboardCardView {
        batteryCard = DashboardCardView(title: "Battery & Power", symbolName: "battery.100percent.bolt", accentColor: VaneTheme.batteryCharging, showsBadge: true)
        batteryCard.setBadge(text: "AC Power", tint: VaneTheme.nominal)

        batteryPercentLabel = VaneLabels.makeMetric("--%", font: VaneTheme.metricHeroFont, color: VaneTheme.primaryText, fixedWidth: 96)
        batteryBar = SegmentedBarView(height: 7)

        let leftStack = NSStackView(views: [batteryPercentLabel, batteryBar])
        leftStack.orientation = .vertical
        leftStack.alignment = .leading
        leftStack.spacing = 5
        leftStack.translatesAutoresizingMaskIntoConstraints = false

        let (pwrCol, pwrVal) = makeMiniStatColumn(title: "SYSTEM", value: "-- W")
        let (adpCol, adpVal) = makeMiniStatColumn(title: "ADAPTER", value: "--")
        let (hlthCol, hlthVal) = makeMiniStatColumn(title: "HEALTH", value: "--")
        let (metaCol, metaVal, metaLbl) = makeMiniStatColumnWithTitleRef(title: "TEMP / TIME", value: "--")

        batteryPowerValue = pwrVal
        batteryAdapterValue = adpVal
        batteryHealthValue = hlthVal
        batteryMetaValue = metaVal
        batteryMetaTitle = metaLbl

        let rightCols = NSStackView(views: [pwrCol, adpCol, hlthCol, metaCol])
        rightCols.orientation = .horizontal
        rightCols.distribution = .fillEqually
        rightCols.alignment = .centerY
        rightCols.spacing = 8
        rightCols.translatesAutoresizingMaskIntoConstraints = false

        let mainRow = NSStackView(views: [leftStack, rightCols])
        mainRow.orientation = .horizontal
        mainRow.alignment = .centerY
        mainRow.spacing = 14
        mainRow.translatesAutoresizingMaskIntoConstraints = false
        batteryCard.contentView.addSubview(mainRow)

        NSLayoutConstraint.activate([
            leftStack.widthAnchor.constraint(equalToConstant: 96),
            batteryBar.widthAnchor.constraint(equalTo: leftStack.widthAnchor),

            mainRow.topAnchor.constraint(equalTo: batteryCard.contentView.topAnchor),
            mainRow.leadingAnchor.constraint(equalTo: batteryCard.contentView.leadingAnchor),
            mainRow.trailingAnchor.constraint(equalTo: batteryCard.contentView.trailingAnchor),
            mainRow.bottomAnchor.constraint(equalTo: batteryCard.contentView.bottomAnchor)
        ])
        return batteryCard
    }

    // MARK: 8. Bluetooth Devices Strip

    private func buildBluetoothCard() -> DashboardCardView {
        btCard = DashboardCardView(title: "Bluetooth Devices", symbolName: "dot.radiowaves.left.and.right", accentColor: VaneTheme.bluetoothAccent, showsBadge: false)
        btCard.setRightSubtitle("0 Connected")

        btEmptyLabel = VaneLabels.make(
            "No Bluetooth peripherals with battery telemetry connected",
            font: VaneTheme.captionFont,
            color: VaneTheme.tertiaryText
        )

        btGridStack = NSStackView()
        btGridStack.orientation = .vertical
        btGridStack.alignment = .leading
        btGridStack.spacing = 6
        btGridStack.translatesAutoresizingMaskIntoConstraints = false
        btGridStack.addArrangedSubview(btEmptyLabel)

        btCard.contentView.addSubview(btGridStack)
        NSLayoutConstraint.activate([
            btGridStack.topAnchor.constraint(equalTo: btCard.contentView.topAnchor),
            btGridStack.leadingAnchor.constraint(equalTo: btCard.contentView.leadingAnchor),
            btGridStack.trailingAnchor.constraint(equalTo: btCard.contentView.trailingAnchor),
            btGridStack.bottomAnchor.constraint(equalTo: btCard.contentView.bottomAnchor)
        ])
        return btCard
    }

    // MARK: - Live In-Place Updates (Zero Teardown)

    func update(snapshot: TelemetrySnapshot, history: TelemetryHistory) {
        guard isViewLoaded else { return }
        updateCPU(snapshot.cpu, history: history)
        updateGPU(snapshot.gpu, history: history)
        updateMemory(snapshot.memory)
        updateDisk(snapshot.disk, fallbackSSDTemp: snapshot.thermals.ssdTemperatureCelsius)
        updateNetwork(snapshot.network, history: history)
        updateThermals(snapshot.thermals)
        updateBattery(snapshot.battery)
    }

    func updateBluetooth(_ devices: [BluetoothDeviceReading]) {
        guard isViewLoaded else { return }
        guard devices != lastBluetoothDevices else { return }
        lastBluetoothDevices = devices

        btCard.setRightSubtitle(devices.isEmpty ? "None" : "\(devices.count) Connected")

        // Remove only arranged row wrappers while reusing chip views from pool
        for view in btGridStack.arrangedSubviews {
            btGridStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        if devices.isEmpty {
            btGridStack.addArrangedSubview(btEmptyLabel)
            return
        }

        while btChipPool.count < devices.count {
            btChipPool.append(BluetoothChipView())
        }

        // Arrange in sleek 2-column rows
        var idx = 0
        while idx < devices.count {
            let chipA = btChipPool[idx]
            chipA.configure(with: devices[idx])

            if idx + 1 < devices.count {
                let chipB = btChipPool[idx + 1]
                chipB.configure(with: devices[idx + 1])
                let pair = NSStackView(views: [chipA, chipB])
                pair.orientation = .horizontal
                pair.distribution = .fillEqually
                pair.spacing = 8
                pair.translatesAutoresizingMaskIntoConstraints = false
                btGridStack.addArrangedSubview(pair)
                pair.widthAnchor.constraint(equalTo: btGridStack.widthAnchor).isActive = true
            } else {
                let spacer = NSView()
                spacer.translatesAutoresizingMaskIntoConstraints = false
                let pair = NSStackView(views: [chipA, spacer])
                pair.orientation = .horizontal
                pair.distribution = .fillEqually
                pair.spacing = 8
                pair.translatesAutoresizingMaskIntoConstraints = false
                btGridStack.addArrangedSubview(pair)
                pair.widthAnchor.constraint(equalTo: btGridStack.widthAnchor).isActive = true
            }
            idx += 2
        }
    }

    // MARK: - Card Updaters

    private func updateCPU(_ cpu: CPUSnapshot, history: TelemetryHistory) {
        VaneLabels.set(cpuHeroLabel, VaneFormat.percent(cpu.totalUsagePercent, decimals: 1))
        VaneLabels.set(
            cpuBreakdownLabel,
            "User \(VaneFormat.percent(cpu.userPercent, decimals: 1))  ·  Sys \(VaneFormat.percent(cpu.systemPercent, decimals: 1))  ·  Idle \(VaneFormat.percent(cpu.idlePercent, decimals: 0))"
        )
        VaneLabels.set(
            cpuLoadLabel,
            "\(VaneFormat.twoDecimals(cpu.loadAverage1m)) · \(VaneFormat.twoDecimals(cpu.loadAverage5m)) · \(VaneFormat.twoDecimals(cpu.loadAverage15m))"
        )

        let thermalTint: NSColor
        switch cpu.thermalState {
        case .nominal: thermalTint = VaneTheme.nominal
        case .fair: thermalTint = VaneTheme.cpuAccent
        case .serious: thermalTint = VaneTheme.warm
        case .critical: thermalTint = VaneTheme.alert
        }
        cpuCard.setBadge(text: cpu.thermalState.label, tint: thermalTint)

        cpuCoreView.update(
            performanceCores: cpu.performanceCoreUsages,
            efficiencyCores: cpu.efficiencyCoreUsages
        )
        cpuSparkline.update(primary: history.cpuUsage)
    }

    private func updateGPU(_ gpu: GPUSnapshot, history: TelemetryHistory) {
        VaneLabels.set(gpuHeroLabel, VaneFormat.percent(gpu.deviceUtilizationPercent, decimals: 0))
        let name = gpu.gpuName.isEmpty ? topology.gpuName : gpu.gpuName
        VaneLabels.set(gpuModelLabel, name)

        let cores = gpu.gpuCoreCount > 0 ? gpu.gpuCoreCount : topology.gpuCoreCount
        if cores > 0 {
            gpuCard.setRightSubtitle("\(cores)-Core")
        }

        VaneLabels.set(gpuRendererValue, VaneFormat.percent(gpu.rendererUtilizationPercent, decimals: 0))
        VaneLabels.set(gpuTilerValue, VaneFormat.percent(gpu.tilerUtilizationPercent, decimals: 0))
        VaneLabels.set(gpuInUseValue, VaneFormat.bytes(gpu.inUseMemoryBytes))
        VaneLabels.set(gpuAllocLabel, "Allocated VRAM: \(VaneFormat.bytes(gpu.allocatedMemoryBytes))")

        gpuSparkline.update(primary: history.gpuUsage)
    }

    private func updateMemory(_ mem: MemorySnapshot) {
        let total = mem.totalBytes > 0 ? mem.totalBytes : topology.totalMemoryBytes
        setCompositeUsage(
            memUsageLabel,
            used: VaneFormat.gigabytes(mem.usedBytes),
            total: VaneFormat.gigabytes(total),
            lastUsed: &lastMemUsedText,
            lastTotal: &lastMemTotalText
        )
        VaneLabels.set(memPercentLabel, VaneFormat.percent(mem.usedPercent, decimals: 0))

        let pressureColor: NSColor
        switch mem.pressureLevel {
        case .normal: pressureColor = VaneTheme.nominal
        case .warning: pressureColor = VaneTheme.warm
        case .critical: pressureColor = VaneTheme.alert
        }
        memCard.setBadge(text: mem.pressureLevel.label, tint: pressureColor)

        if total > 0 {
            let inv = 1.0 / Double(total)
            scratchSegments.removeAll(keepingCapacity: true)
            scratchSegments.append(.init(fraction: CGFloat(Double(mem.appBytes) * inv), color: VaneTheme.memApp))
            scratchSegments.append(.init(fraction: CGFloat(Double(mem.wiredBytes) * inv), color: VaneTheme.memWired))
            scratchSegments.append(.init(fraction: CGFloat(Double(mem.compressedBytes) * inv), color: VaneTheme.memCompressed))
            scratchSegments.append(.init(fraction: CGFloat(Double(mem.cachedBytes) * inv), color: VaneTheme.memCached))
            memBar.setSegments(scratchSegments)
        }

        VaneLabels.set(memAppLabel, "App \(VaneFormat.gigabytes(mem.appBytes))")
        VaneLabels.set(memWiredLabel, "Wired \(VaneFormat.gigabytes(mem.wiredBytes))")
        VaneLabels.set(memCompressedLabel, "Comp \(VaneFormat.gigabytes(mem.compressedBytes))")
        VaneLabels.set(memCachedLabel, "Cache \(VaneFormat.gigabytes(mem.cachedBytes))")

        if mem.swapTotalBytes > 0 {
            VaneLabels.set(memSwapLabel, "Swap: \(VaneFormat.bytes(mem.swapUsedBytes)) / \(VaneFormat.bytes(mem.swapTotalBytes))")
        } else {
            VaneLabels.set(memSwapLabel, "Swap: \(VaneFormat.bytes(mem.swapUsedBytes))")
        }
        VaneLabels.set(memFreeLabel, "Free: \(VaneFormat.gigabytes(mem.freeBytes))")
    }

    private func updateDisk(_ disk: DiskSnapshot, fallbackSSDTemp: Double?) {
        setCompositeUsage(
            diskUsageLabel,
            used: VaneFormat.bytes(disk.usedBytes, decimal: true),
            total: VaneFormat.bytes(disk.totalBytes, decimal: true),
            lastUsed: &lastDiskUsedText,
            lastTotal: &lastDiskTotalText
        )
        VaneLabels.set(diskPercentLabel, VaneFormat.percent(disk.usedPercent, decimals: 0))

        if let temp = disk.ssdTemperatureCelsius ?? fallbackSSDTemp, temp > 0 {
            diskCard.setBadge(text: VaneFormat.temperature(temp), tint: VaneTheme.thermalColor(celsius: temp))
        } else {
            diskCard.setBadge(text: nil, tint: VaneTheme.nominal)
        }

        if disk.totalBytes > 0 {
            let inv = 1.0 / Double(disk.totalBytes)
            let nonPurgeableUsed = disk.usedBytes > disk.purgeableBytes ? (disk.usedBytes - disk.purgeableBytes) : disk.usedBytes
            scratchSegments.removeAll(keepingCapacity: true)
            scratchSegments.append(.init(fraction: CGFloat(Double(nonPurgeableUsed) * inv), color: VaneTheme.diskUsed))
            scratchSegments.append(.init(fraction: CGFloat(Double(disk.purgeableBytes) * inv), color: VaneTheme.diskPurgeable))
            diskBar.setSegments(scratchSegments)
        }

        VaneLabels.set(diskAvailLabel, "Avail: \(VaneFormat.bytes(disk.availableBytes, decimal: true))")
        VaneLabels.set(diskPurgeableLabel, "Purge: \(VaneFormat.bytes(disk.purgeableBytes, decimal: true))")

        VaneLabels.set(diskReadRateLabel, "↓ \(VaneFormat.bytesPerSec(disk.readBytesPerSecond))")
        VaneLabels.set(diskReadIOPSLabel, "\(VaneFormat.iops(disk.readIOPS)) R IOPS")
        VaneLabels.set(diskWriteRateLabel, "↑ \(VaneFormat.bytesPerSec(disk.writeBytesPerSecond))")
        VaneLabels.set(diskWriteIOPSLabel, "\(VaneFormat.iops(disk.writeIOPS)) W IOPS")
    }

    private func updateNetwork(_ net: NetworkSnapshot, history: TelemetryHistory) {
        VaneLabels.set(netInterfaceLabel, net.interfaceDisplayName)
        VaneLabels.set(netIPLabel, net.localIPAddress ?? (net.isConnected ? "Active" : "Offline"))

        if let vpn = net.activeVPNInterface {
            netCard.setBadge(text: "VPN · \(vpn)", tint: VaneTheme.gpuAccent)
        } else {
            netCard.setBadge(text: nil, tint: VaneTheme.netDown)
        }

        VaneLabels.set(netDownLabel, "↓ \(VaneFormat.bytesPerSec(net.downloadBytesPerSecond))")
        VaneLabels.set(netUpLabel, "↑ \(VaneFormat.bytesPerSec(net.uploadBytesPerSecond))")

        netSparkline.update(
            primary: history.networkDownBytesPerSec,
            secondary: history.networkUpBytesPerSec
        )

        VaneLabels.set(
            netTotalsLabel,
            "Σ ↓\(VaneFormat.bytes(net.sessionDownloadBytes)) · ↑\(VaneFormat.bytes(net.sessionUploadBytes))"
        )

        if let rssi = net.wifiRSSI {
            if let speed = net.wifiLinkSpeedMbps, speed > 0 {
                VaneLabels.set(netWifiLabel, "\(rssi) dBm · \(Int(speed.rounded()))M")
            } else {
                VaneLabels.set(netWifiLabel, "\(rssi) dBm")
            }
        } else {
            VaneLabels.set(netWifiLabel, net.isConnected ? net.interfaceKind.label : "Offline")
        }
    }

    private func updateThermals(_ thermals: ThermalSnapshot) {
        if let primary = thermals.primaryTemperatureCelsius {
            thermalCard.setBadge(text: VaneFormat.temperature(primary), tint: VaneTheme.thermalColor(celsius: primary))
        } else {
            thermalCard.setBadge(text: "--°C", tint: VaneTheme.tertiaryText)
        }

        // Fans
        if thermals.fans.isEmpty {
            if fanlessLabel.isHidden { fanlessLabel.isHidden = false }
            for row in fanRowPool where !row.isHidden { row.isHidden = true }
        } else {
            if !fanlessLabel.isHidden { fanlessLabel.isHidden = true }
            let visibleFans = min(thermals.fans.count, 3)
            while fanRowPool.count < visibleFans {
                let row = CompactMeterRow(name: "Fan \(fanRowPool.count)", barWidth: 66)
                fanRowPool.append(row)
                fanRowsContainer.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: fanRowsContainer.widthAnchor).isActive = true
            }
            for i in 0..<fanRowPool.count {
                if i < visibleFans {
                    let fan = thermals.fans[i]
                    if fanRowPool[i].isHidden { fanRowPool[i].isHidden = false }
                    let frac = fan.utilizationPercent / 100.0
                    let color = VaneTheme.utilizationColor(percent: fan.utilizationPercent, base: VaneTheme.fanAccent)
                    fanRowPool[i].update(
                        name: fan.name,
                        fraction: frac,
                        valueText: VaneFormat.rpm(fan.currentRPM),
                        tint: color
                    )
                } else {
                    if !fanRowPool[i].isHidden { fanRowPool[i].isHidden = true }
                }
            }
        }

        // Top 4 key thermal domains
        let entries: [(String, Double?)] = [
            ("CPU", thermals.cpuTemperatureCelsius),
            ("GPU", thermals.gpuTemperatureCelsius),
            ("SoC", thermals.socTemperatureCelsius),
            ("SSD", thermals.ssdTemperatureCelsius ?? thermals.batteryTemperatureCelsius)
        ]

        for (i, row) in thermalSensorRows.enumerated() {
            let (label, tempOpt) = entries[i]
            let displayLabel = (i == 3 && thermals.ssdTemperatureCelsius == nil && thermals.batteryTemperatureCelsius != nil)
                ? "Battery"
                : label
            if let temp = tempOpt, temp > 0 {
                let norm = max(0.0, min(1.0, (temp - 25.0) / 80.0))
                row.update(
                    name: displayLabel,
                    fraction: norm,
                    valueText: VaneFormat.temperature(temp, decimals: 1),
                    tint: VaneTheme.thermalColor(celsius: temp)
                )
            } else {
                row.update(name: displayLabel, fraction: 0, valueText: "--°C", tint: VaneTheme.tertiaryText)
            }
        }
    }

    private func updateBattery(_ bat: BatterySnapshot) {
        if !bat.isPresent {
            batteryCard.setBadge(text: "Desktop AC", tint: VaneTheme.nominal)
            VaneLabels.set(batteryPercentLabel, "AC")
            batteryBar.setProgress(1.0, color: VaneTheme.nominal)
            VaneLabels.set(batteryPowerValue, bat.systemPowerWatts.map(VaneFormat.watts) ?? "-- W")
            VaneLabels.set(batteryAdapterValue, bat.adapterWatts.map { "\($0) W" } ?? "Mains")
            VaneLabels.set(batteryHealthValue, "N/A")
            VaneLabels.set(batteryMetaTitle, "STATUS")
            VaneLabels.set(batteryMetaValue, "No Battery")
            return
        }

        let isHold = bat.isOptimizedChargingHold || bat.chargingState == .onHold80
        let batColor = VaneTheme.batteryColor(percent: bat.chargePercent, isCharging: bat.isCharging, isHold: isHold)
        batteryCard.setBadge(text: bat.chargingState.label, tint: batColor)

        VaneLabels.set(batteryPercentLabel, VaneFormat.percent(bat.chargePercent, decimals: 0))
        batteryBar.setProgress(bat.chargePercent / 100.0, color: batColor)

        if let sysW = bat.systemPowerWatts, sysW > 0.05 {
            VaneLabels.set(batteryPowerValue, VaneFormat.watts(sysW))
        } else if let batW = bat.batteryPowerWatts, abs(batW) > 0.05 {
            VaneLabels.set(batteryPowerValue, VaneFormat.watts(abs(batW)))
        } else {
            VaneLabels.set(batteryPowerValue, "-- W")
        }

        if let adapter = bat.adapterWatts, adapter > 0 {
            VaneLabels.set(batteryAdapterValue, "\(adapter) W")
        } else {
            VaneLabels.set(batteryAdapterValue, bat.isExternalPowerConnected ? "AC" : "Battery")
        }

        if bat.healthPercent > 0 {
            VaneLabels.set(batteryHealthValue, "\(Int(bat.healthPercent.rounded()))% · \(bat.cycleCount)c")
        } else {
            VaneLabels.set(batteryHealthValue, "\(bat.cycleCount) cyc")
        }

        let tempStr = bat.temperatureCelsius.map { VaneFormat.temperature($0, decimals: 0) } ?? "--°C"
        if let mins = bat.timeRemainingMinutes, mins > 0 {
            VaneLabels.set(batteryMetaTitle, bat.isCharging ? "TEMP / FULL" : "TEMP / LEFT")
            VaneLabels.set(batteryMetaValue, "\(tempStr) · \(VaneFormat.minutesRemaining(mins))")
        } else {
            VaneLabels.set(batteryMetaTitle, "BATTERY TEMP")
            VaneLabels.set(batteryMetaValue, tempStr)
        }
    }

    private func setCompositeUsage(
        _ field: NSTextField,
        used: String,
        total: String,
        lastUsed: inout String,
        lastTotal: inout String
    ) {
        guard used != lastUsed || total != lastTotal else { return }
        lastUsed = used
        lastTotal = total
        let attr = NSMutableAttributedString(string: used, attributes: usagePrimaryAttrs)
        attr.append(NSAttributedString(string: " / \(total)", attributes: usageSecondaryAttrs))
        field.attributedStringValue = attr
    }

    // MARK: - Mini Layout Factories

    private func makeSpaceBetweenRow(left: NSView, right: NSView) -> NSStackView {
        let spacer = LayerBackedEmptyView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [left, spacer, right])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 4
        row.translatesAutoresizingMaskIntoConstraints = false
        return row
    }

    private func makeMiniStatColumn(title: String, value: String) -> (NSStackView, NSTextField) {
        let (stack, val, _) = makeMiniStatColumnWithTitleRef(title: title, value: value)
        return (stack, val)
    }

    private func makeMiniStatColumnWithTitleRef(title: String, value: String) -> (NSStackView, NSTextField, NSTextField) {
        let titleLbl = VaneLabels.makeMetric(title, font: VaneTheme.metricMicroFont, color: VaneTheme.tertiaryText)
        let valLbl = VaneLabels.makeMetric(value, font: VaneTheme.metricSmallFont, color: VaneTheme.primaryText)
        let stack = NSStackView(views: [titleLbl, valLbl])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        titleLbl.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        valLbl.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        return (stack, valLbl, titleLbl)
    }

    private func makeLegendItem(dotColor: NSColor, text: String) -> (NSStackView, NSTextField) {
        let dot = ColorDotView(color: dotColor, diameter: 6)
        let lbl = VaneLabels.makeMetric(text, font: VaneTheme.metricMicroFont, color: VaneTheme.secondaryText, fixedWidth: 102)
        let stack = NSStackView(views: [dot, lbl])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        return (stack, lbl)
    }
}

// MARK: - Supporting Lightweight Subviews

@MainActor
final class FlippedView: NSView {
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    override func makeBackingLayer() -> CALayer {
        let layer = super.makeBackingLayer()
        layer.contentsFormat = .RGBA8Uint
        return layer
    }
}

@MainActor
final class ColorDotView: NSView {
    private let dotColor: NSColor

    override var wantsUpdateLayer: Bool { true }

    override func makeBackingLayer() -> CALayer {
        let layer = super.makeBackingLayer()
        layer.contentsFormat = .RGBA8Uint
        return layer
    }

    init(color: NSColor, diameter: CGFloat = 6) {
        self.dotColor = color
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layer?.cornerRadius = diameter * 0.5
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: diameter),
            heightAnchor.constraint(equalToConstant: diameter)
        ])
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
        layer?.backgroundColor = VaneTheme.resolvedCGColor(dotColor, for: effectiveAppearance)
    }
}

@MainActor
final class HairlineDividerView: NSView {
    override var wantsUpdateLayer: Bool { true }

    override func makeBackingLayer() -> CALayer {
        let layer = super.makeBackingLayer()
        layer.contentsFormat = .RGBA8Uint
        return layer
    }

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        heightAnchor.constraint(equalToConstant: 1.0).isActive = true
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
        layer?.backgroundColor = VaneTheme.resolvedCGColor(VaneTheme.divider, for: effectiveAppearance)
    }
}

/// Compact horizontal meter row (label | SegmentedBarView | tabular value) used in Fans & Thermals.
@MainActor
final class CompactMeterRow: NSView {
    override var wantsUpdateLayer: Bool { true }
    private let nameLabel: NSTextField

    override func makeBackingLayer() -> CALayer {
        let layer = super.makeBackingLayer()
        layer.contentsFormat = .RGBA8Uint
        return layer
    }
    private let barView: SegmentedBarView
    private let valueLabel: NSTextField

    init(name: String, barWidth: CGFloat = 68) {
        self.nameLabel = VaneLabels.makeMetric(name, font: VaneTheme.captionMediumFont, color: VaneTheme.secondaryText)
        self.barView = SegmentedBarView(height: 5)
        self.valueLabel = VaneLabels.makeMetric("--", font: VaneTheme.metricMicroFont, color: VaneTheme.primaryText, alignment: .right, fixedWidth: 56)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        addSubview(nameLabel)
        addSubview(barView)
        addSubview(valueLabel)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 15),

            nameLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            nameLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            nameLabel.trailingAnchor.constraint(equalTo: barView.leadingAnchor, constant: -6),

            barView.widthAnchor.constraint(equalToConstant: barWidth),
            barView.centerYAnchor.constraint(equalTo: centerYAnchor),
            barView.trailingAnchor.constraint(equalTo: valueLabel.leadingAnchor, constant: -6),

            valueLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
            valueLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func update(name: String, fraction: Double, valueText: String, tint: NSColor) {
        VaneLabels.set(nameLabel, name)
        barView.setProgress(fraction, color: tint)
        VaneLabels.set(valueLabel, valueText)
        VaneLabels.setColor(valueLabel, tint)
    }
}

/// Compact translucent pill chip representing one connected Bluetooth peripheral.
@MainActor
final class BluetoothChipView: NSView {
    private let iconView: NSImageView
    private let nameLabel: NSTextField
    private let batteryBar: SegmentedBarView
    private let pctLabel: NSTextField

    override var wantsUpdateLayer: Bool { true }

    override func makeBackingLayer() -> CALayer {
        let layer = super.makeBackingLayer()
        layer.contentsFormat = .RGBA8Uint
        return layer
    }

    init() {
        self.iconView = VaneLabels.makeSymbol("dot.radiowaves.left.and.right", pointSize: 11, weight: .medium, tint: VaneTheme.bluetoothAccent)
        self.nameLabel = VaneLabels.make("", font: VaneTheme.captionMediumFont, color: VaneTheme.primaryText)
        self.batteryBar = SegmentedBarView(height: 4.5)
        self.pctLabel = VaneLabels.make("--", font: VaneTheme.metricMicroFont, color: VaneTheme.secondaryText, alignment: .right)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layer?.cornerRadius = 7
        layer?.borderWidth = 0.5

        addSubview(iconView)
        addSubview(nameLabel)
        addSubview(batteryBar)
        addSubview(pctLabel)

        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        pctLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 26),

            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 14),
            iconView.heightAnchor.constraint(equalToConstant: 14),

            nameLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 6),
            nameLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: batteryBar.leadingAnchor, constant: -6),

            batteryBar.widthAnchor.constraint(equalToConstant: 32),
            batteryBar.centerYAnchor.constraint(equalTo: centerYAnchor),
            batteryBar.trailingAnchor.constraint(equalTo: pctLabel.leadingAnchor, constant: -5),

            pctLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            pctLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        updateLayer()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(with device: BluetoothDeviceReading) {
        let cfg = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
        iconView.image = NSImage(systemSymbolName: device.category.sfSymbolName, accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
        VaneLabels.set(nameLabel, device.name)

        if let left = device.leftBatteryPercent, let right = device.rightBatteryPercent {
            let avg = Double(left + right) * 0.5
            let tint = VaneTheme.batteryColor(percent: avg, isCharging: false, isHold: false)
            batteryBar.isHidden = true
            VaneLabels.set(pctLabel, "L \(left)% · R \(right)%")
            VaneLabels.setColor(pctLabel, tint)
        } else if let pct = device.batteryPercent {
            let tint = VaneTheme.batteryColor(percent: Double(pct), isCharging: false, isHold: false)
            batteryBar.isHidden = false
            batteryBar.setProgress(Double(pct) / 100.0, color: tint)
            VaneLabels.set(pctLabel, "\(pct)%")
            VaneLabels.setColor(pctLabel, tint)
        } else {
            batteryBar.isHidden = true
            VaneLabels.set(pctLabel, "Connected")
            VaneLabels.setColor(pctLabel, VaneTheme.tertiaryText)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func updateLayer() {
        layer?.backgroundColor = VaneTheme.resolvedCGColor(VaneTheme.controlWell, for: effectiveAppearance)
        layer?.borderColor = VaneTheme.resolvedCGColor(VaneTheme.divider, for: effectiveAppearance)
    }
}
