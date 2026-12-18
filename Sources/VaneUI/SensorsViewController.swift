import AppKit
import CoreGraphics
import VaneCore

/// Deep-dive view of all detected SMC fans (current, min, target, max RPM) and all
/// Apple Silicon IOHID/SMC thermal sensors grouped by hardware domain.
/// Reuses all fan and sensor row subviews in place with zero per-tick teardown.
@MainActor
final class SensorsViewController: NSViewController {
    private var scrollView: NSScrollView!
    private var documentStack: NSStackView!

    // Summary strip
    private var summaryCard: DashboardCardView!
    private var cpuSummaryVal: NSTextField!
    private var gpuSummaryVal: NSTextField!
    private var socSummaryVal: NSTextField!
    private var peakSummaryVal: NSTextField!

    // Fans section
    private var fansCard: DashboardCardView!
    private var fansStack: NSStackView!
    private var fanlessLabel: NSTextField!
    private var fanRowPool: [FanDetailRowView] = []

    // Categorized sensor sections (rebuilt ONLY if sensor ID topology changes)
    private var categoriesStack: NSStackView!
    private var categorySections: [ThermalCategory: SensorCategorySection] = [:]
    private var lastSensorTopologyHash: Int = 0
    private var lastSensorCount: Int = -1
    private var emptySensorsLabel: NSTextField!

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

        buildLayout()
    }

    private func buildLayout() {
        // 1. Thermal Overview Strip
        summaryCard = DashboardCardView(title: "Thermal Summary", symbolName: "thermometer.high", accentColor: VaneTheme.warm, showsBadge: false)
        summaryCard.setRightSubtitle("0 Sensors")

        let (cCol, cVal) = makeSummaryItem(title: "CPU AVG")
        let (gCol, gVal) = makeSummaryItem(title: "GPU")
        let (sCol, sVal) = makeSummaryItem(title: "SOC")
        let (pCol, pVal) = makeSummaryItem(title: "HOTTEST")
        cpuSummaryVal = cVal
        gpuSummaryVal = gVal
        socSummaryVal = sVal
        peakSummaryVal = pVal

        let sumRow = NSStackView(views: [cCol, gCol, sCol, pCol])
        sumRow.orientation = .horizontal
        sumRow.distribution = .fillEqually
        sumRow.alignment = .centerY
        sumRow.spacing = 8
        sumRow.translatesAutoresizingMaskIntoConstraints = false
        summaryCard.contentView.addSubview(sumRow)

        NSLayoutConstraint.activate([
            sumRow.topAnchor.constraint(equalTo: summaryCard.contentView.topAnchor),
            sumRow.leadingAnchor.constraint(equalTo: summaryCard.contentView.leadingAnchor),
            sumRow.trailingAnchor.constraint(equalTo: summaryCard.contentView.trailingAnchor),
            sumRow.bottomAnchor.constraint(equalTo: summaryCard.contentView.bottomAnchor)
        ])

        // 2. SMC Fans Card
        fansCard = DashboardCardView(title: "Cooling Fans", symbolName: "fanblades", accentColor: VaneTheme.fanAccent, showsBadge: true)
        fansCard.setBadge(text: "Checking...", tint: VaneTheme.tertiaryText)

        fansStack = NSStackView()
        fansStack.orientation = .vertical
        fansStack.alignment = .leading
        fansStack.spacing = 8
        fansStack.translatesAutoresizingMaskIntoConstraints = false

        fanlessLabel = VaneLabels.make(
            "Passive Cooling — No active SMC fans detected on this Mac.",
            font: VaneTheme.captionFont,
            color: VaneTheme.tertiaryText
        )
        fansStack.addArrangedSubview(fanlessLabel)
        fansCard.contentView.addSubview(fansStack)

        NSLayoutConstraint.activate([
            fansStack.topAnchor.constraint(equalTo: fansCard.contentView.topAnchor),
            fansStack.leadingAnchor.constraint(equalTo: fansCard.contentView.leadingAnchor),
            fansStack.trailingAnchor.constraint(equalTo: fansCard.contentView.trailingAnchor),
            fansStack.bottomAnchor.constraint(equalTo: fansCard.contentView.bottomAnchor)
        ])

        // 3. Grouped Sensor Sections Stack
        categoriesStack = NSStackView()
        categoriesStack.orientation = .vertical
        categoriesStack.alignment = .leading
        categoriesStack.spacing = VaneTheme.cardSpacing
        categoriesStack.translatesAutoresizingMaskIntoConstraints = false

        emptySensorsLabel = VaneLabels.make(
            "Sampling hardware thermal sensors...",
            font: VaneTheme.captionFont,
            color: VaneTheme.tertiaryText
        )
        categoriesStack.addArrangedSubview(emptySensorsLabel)

        for section in [summaryCard!, fansCard!, categoriesStack!] {
            documentStack.addArrangedSubview(section)
            section.widthAnchor.constraint(equalTo: documentStack.widthAnchor).isActive = true
        }
    }

    private func makeSummaryItem(title: String) -> (NSStackView, NSTextField) {
        let titleLbl = VaneLabels.make(title, font: VaneTheme.metricMicroFont, color: VaneTheme.tertiaryText)
        let valLbl = VaneLabels.make("--°C", font: VaneTheme.metricLargeFont, color: VaneTheme.primaryText)
        let stack = NSStackView(views: [titleLbl, valLbl])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        return (stack, valLbl)
    }

    // MARK: - Live In-Place Update

    func update(snapshot: TelemetrySnapshot) {
        guard isViewLoaded else { return }
        let thermals = snapshot.thermals

        summaryCard.setRightSubtitle("\(thermals.sensors.count) Sensors")
        updateTempValue(cpuSummaryVal, thermals.cpuTemperatureCelsius)
        updateTempValue(gpuSummaryVal, thermals.gpuTemperatureCelsius)
        updateTempValue(socSummaryVal, thermals.socTemperatureCelsius)
        updateTempValue(peakSummaryVal, thermals.hottestTemperatureCelsius)

        updateFans(thermals.fans)
        updateSensors(thermals.sensors)
    }

    private func updateTempValue(_ field: NSTextField, _ temp: Double?) {
        if let t = temp, t > 0 {
            VaneLabels.set(field, VaneFormat.temperature(t, decimals: 1))
            VaneLabels.setColor(field, VaneTheme.thermalColor(celsius: t))
        } else {
            VaneLabels.set(field, "--°C")
            VaneLabels.setColor(field, VaneTheme.tertiaryText)
        }
    }

    private func updateFans(_ fans: [FanReading]) {
        if fans.isEmpty {
            fansCard.setBadge(text: "Passive", tint: VaneTheme.nominal)
            if fanlessLabel.isHidden { fanlessLabel.isHidden = false }
            for row in fanRowPool where !row.isHidden { row.isHidden = true }
            return
        }

        let maxRPM = fans.map(\.currentRPM).max() ?? 0
        fansCard.setBadge(
            text: "\(fans.count) \(fans.count == 1 ? "Fan" : "Fans") · \(VaneFormat.rpm(maxRPM))",
            tint: VaneTheme.fanAccent
        )
        if !fanlessLabel.isHidden { fanlessLabel.isHidden = true }

        while fanRowPool.count < fans.count {
            let row = FanDetailRowView()
            fanRowPool.append(row)
            fansStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: fansStack.widthAnchor).isActive = true
        }

        for i in 0..<fanRowPool.count {
            if i < fans.count {
                if fanRowPool[i].isHidden { fanRowPool[i].isHidden = false }
                fanRowPool[i].update(fan: fans[i])
            } else {
                if !fanRowPool[i].isHidden { fanRowPool[i].isHidden = true }
            }
        }
    }

    private func updateSensors(_ sensors: [ThermalSensorReading]) {
        // Compute lightweight structural fingerprint of sensor IDs + categories
        var hasher = Hasher()
        for s in sensors {
            hasher.combine(s.id)
            hasher.combine(s.category)
        }
        let topologyHash = hasher.finalize()

        if topologyHash != lastSensorTopologyHash || sensors.count != lastSensorCount {
            lastSensorTopologyHash = topologyHash
            lastSensorCount = sensors.count
            rebuildSensorSections(for: sensors)
        }

        // Fast in-place value update across all category cards
        var grouped: [ThermalCategory: [ThermalSensorReading]] = [:]
        for s in sensors {
            grouped[s.category, default: []].append(s)
        }

        for (category, section) in categorySections {
            guard let list = grouped[category], !list.isEmpty else { continue }
            section.update(readings: list)
        }
    }

    private func rebuildSensorSections(for sensors: [ThermalSensorReading]) {
        for subview in categoriesStack.arrangedSubviews {
            categoriesStack.removeArrangedSubview(subview)
            subview.removeFromSuperview()
        }
        categorySections.removeAll(keepingCapacity: true)

        if sensors.isEmpty {
            categoriesStack.addArrangedSubview(emptySensorsLabel)
            return
        }

        var grouped: [ThermalCategory: [ThermalSensorReading]] = [:]
        for s in sensors {
            grouped[s.category, default: []].append(s)
        }

        for category in ThermalCategory.allCases.sorted(by: { $0.sortOrder < $1.sortOrder }) {
            guard let items = grouped[category], !items.isEmpty else { continue }
            let sortedItems = items.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            let section = SensorCategorySection(category: category, initialSensors: sortedItems)
            categorySections[category] = section
            categoriesStack.addArrangedSubview(section.card)
            section.card.widthAnchor.constraint(equalTo: categoriesStack.widthAnchor).isActive = true
        }
    }
}

// MARK: - Fan Detail Row

@MainActor
private final class FanDetailRowView: NSView {
    override var wantsUpdateLayer: Bool { true }
    private let nameLabel: NSTextField
    private let rpmLabel: NSTextField
    private let pctLabel: NSTextField
    private let metaLabel: NSTextField
    private let barView: SegmentedBarView

    init() {
        self.nameLabel = VaneLabels.make("Fan", font: VaneTheme.labelMediumFont, color: VaneTheme.primaryText)
        self.rpmLabel = VaneLabels.make("0 RPM", font: VaneTheme.metricMediumFont, color: VaneTheme.fanAccent, alignment: .right)
        self.pctLabel = VaneLabels.make("0%", font: VaneTheme.metricMicroFont, color: VaneTheme.secondaryText, alignment: .right)
        self.metaLabel = VaneLabels.make("Min 0 · Target 0 · Max 0 RPM", font: VaneTheme.metricMicroFont, color: VaneTheme.tertiaryText)
        self.barView = SegmentedBarView(height: 6)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let topRow = NSStackView(views: [nameLabel, spacer, rpmLabel, pctLabel])
        topRow.orientation = .horizontal
        topRow.alignment = .firstBaseline
        topRow.spacing = 6
        topRow.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [topRow, barView, metaLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),

            topRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            barView.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func update(fan: FanReading) {
        let pct = fan.utilizationPercent
        let tint = VaneTheme.utilizationColor(percent: pct, base: VaneTheme.fanAccent)

        VaneLabels.set(nameLabel, fan.name)
        VaneLabels.set(rpmLabel, VaneFormat.rpm(fan.currentRPM))
        VaneLabels.setColor(rpmLabel, tint)
        VaneLabels.set(pctLabel, VaneFormat.percent(pct, decimals: 0))

        let frac = pct / 100.0
        barView.setProgress(frac, color: tint)

        let minStr = VaneFormat.groupedInt(Int(fan.minRPM.rounded()))
        let tgtStr = VaneFormat.groupedInt(Int(fan.targetRPM.rounded()))
        let maxStr = VaneFormat.groupedInt(Int(fan.maxRPM.rounded()))
        VaneLabels.set(metaLabel, "Min \(minStr)  ·  Target \(tgtStr)  ·  Max \(maxStr) RPM")
    }
}

// MARK: - Sensor Category Card & Rows

@MainActor
private final class SensorCategorySection {
    let card: DashboardCardView
    private var rowsByID: [String: SensorDetailRowView] = [:]

    init(category: ThermalCategory, initialSensors: [ThermalSensorReading]) {
        let (symbol, accent) = Self.style(for: category)
        self.card = DashboardCardView(title: category.title, symbolName: symbol, accentColor: accent, showsBadge: true)

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false

        for sensor in initialSensors {
            let row = SensorDetailRowView(name: sensor.name)
            rowsByID[sensor.id] = row
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        card.contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.contentView.topAnchor),
            stack.leadingAnchor.constraint(equalTo: card.contentView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: card.contentView.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: card.contentView.bottomAnchor)
        ])
    }

    func update(readings: [ThermalSensorReading]) {
        var sum = 0.0
        var peak = 0.0
        var validCount = 0

        for r in readings {
            if r.temperatureCelsius > 0 {
                sum += r.temperatureCelsius
                if r.temperatureCelsius > peak { peak = r.temperatureCelsius }
                validCount += 1
            }
            rowsByID[r.id]?.update(celsius: r.temperatureCelsius)
        }

        if validCount > 0 {
            let avg = sum / Double(validCount)
            card.setRightSubtitle("\(validCount) sensors")
            card.setBadge(
                text: "Avg \(VaneFormat.temperature(avg)) · Peak \(VaneFormat.temperature(peak))",
                tint: VaneTheme.thermalColor(celsius: peak)
            )
        } else {
            card.setBadge(text: "--°C", tint: VaneTheme.tertiaryText)
        }
    }

    private static func style(for category: ThermalCategory) -> (String, NSColor) {
        switch category {
        case .cpu: return ("cpu", VaneTheme.cpuAccent)
        case .gpu: return ("square.stack.3d.up", VaneTheme.gpuAccent)
        case .soc: return ("memorychip", VaneTheme.eCore)
        case .storage: return ("internaldrive", VaneTheme.diskUsed)
        case .battery: return ("battery.100percent", VaneTheme.nominal)
        case .other: return ("sensor.tag.radiowaves.forward", VaneTheme.secondaryText)
        }
    }
}

@MainActor
private final class SensorDetailRowView: NSView {
    override var wantsUpdateLayer: Bool { true }
    private let nameLabel: NSTextField
    private let barView: SegmentedBarView
    private let tempLabel: NSTextField

    init(name: String) {
        self.nameLabel = VaneLabels.make(name, font: VaneTheme.labelFont, color: VaneTheme.primaryText)
        self.barView = SegmentedBarView(height: 5.5)
        self.tempLabel = VaneLabels.make("--°C", font: VaneTheme.metricSmallFont, color: VaneTheme.secondaryText, alignment: .right)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        addSubview(nameLabel)
        addSubview(barView)
        addSubview(tempLabel)

        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tempLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 18),

            nameLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            nameLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: barView.leadingAnchor, constant: -10),

            barView.widthAnchor.constraint(equalToConstant: 112),
            barView.centerYAnchor.constraint(equalTo: centerYAnchor),
            barView.trailingAnchor.constraint(equalTo: tempLabel.leadingAnchor, constant: -10),

            tempLabel.widthAnchor.constraint(equalToConstant: 48),
            tempLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
            tempLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func update(celsius: Double) {
        if celsius > 0 {
            let tint = VaneTheme.thermalColor(celsius: celsius)
            let norm = max(0.0, min(1.0, (celsius - 25.0) / 80.0))
            barView.setProgress(norm, color: tint)
            VaneLabels.set(tempLabel, VaneFormat.temperature(celsius, decimals: 1))
            VaneLabels.setColor(tempLabel, tint)
        } else {
            barView.setProgress(0, color: VaneTheme.tertiaryText)
            VaneLabels.set(tempLabel, "--°C")
            VaneLabels.setColor(tempLabel, VaneTheme.tertiaryText)
        }
    }
}
