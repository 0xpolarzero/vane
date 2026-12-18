import AppKit
import CoreGraphics
import QuartzCore
import VaneCore

extension VaneTab {
    var symbolName: String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .processes: return "list.bullet.rectangle"
        case .sensors: return "thermometer.medium"
        case .settings: return "slider.horizontal.3"
        }
    }
}

/// Sleek native macOS pill tab bar for the Vane window header.
@MainActor
public final class PillTabBarView: NSView {
    public var onSelectTab: ((VaneTab) -> Void)?
    public private(set) var selectedTab: VaneTab = .overview

    private var tabButtons: [VaneTab: TabButton] = [:]
    private let stackView: NSStackView

    public override var wantsUpdateLayer: Bool { true }

    public override func makeBackingLayer() -> CALayer {
        let layer = super.makeBackingLayer()
        layer.contentsFormat = .RGBA8Uint
        return layer
    }

    public init() {
        self.stackView = NSStackView()
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layer?.cornerRadius = 8
        layer?.borderWidth = 0.5

        stackView.orientation = .horizontal
        stackView.alignment = .centerY
        stackView.distribution = .fill
        stackView.spacing = 2
        stackView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stackView)

        NSLayoutConstraint.activate([
            stackView.topAnchor.constraint(equalTo: topAnchor, constant: 2.5),
            stackView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2.5),
            stackView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2.5),
            stackView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2.5)
        ])

        for tab in VaneTab.allCases {
            let btn = TabButton(tab: tab)
            btn.onClick = { [weak self] in
                self?.select(tab, notify: true)
            }
            tabButtons[tab] = btn
            stackView.addArrangedSubview(btn)
        }

        select(.overview, notify: false)
        updateLayer()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public func select(_ tab: VaneTab, notify: Bool) {
        selectedTab = tab
        for (t, button) in tabButtons {
            button.isSelectedTab = (t == tab)
        }
        if notify {
            onSelectTab?(tab)
        }
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    public override func updateLayer() {
        layer?.backgroundColor = VaneTheme.resolvedCGColor(VaneTheme.controlWell, for: effectiveAppearance)
        layer?.borderColor = VaneTheme.resolvedCGColor(VaneTheme.divider, for: effectiveAppearance)
    }

    // MARK: - TabButton

    @MainActor
    private final class TabButton: NSButton {
        let tab: VaneTab
        var onClick: (() -> Void)?

        override func makeBackingLayer() -> CALayer {
            let layer = super.makeBackingLayer()
            layer.contentsFormat = .RGBA8Uint
            return layer
        }

        var isSelectedTab: Bool = false {
            didSet {
                if oldValue != isSelectedTab {
                    applyAppearance()
                }
            }
        }

        init(tab: VaneTab) {
            self.tab = tab
            super.init(frame: .zero)
            translatesAutoresizingMaskIntoConstraints = false
            isBordered = false
            bezelStyle = .regularSquare
            setButtonType(.momentaryChange)
            title = tab.title
            font = VaneTheme.tabFont
            wantsLayer = true
            layer?.cornerRadius = 6
            layer?.borderWidth = 0.5
            target = self
            action = #selector(handleClick)

            heightAnchor.constraint(equalToConstant: 23).isActive = true
            setContentHuggingPriority(.required, for: .horizontal)
            setContentCompressionResistancePriority(.required, for: .horizontal)
            applyAppearance()
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) is not supported")
        }

        override var intrinsicContentSize: NSSize {
            let base = super.intrinsicContentSize
            return NSSize(width: base.width + 13, height: 23)
        }

        @objc private func handleClick() {
            onClick?()
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            applyAppearance()
        }

        private func applyAppearance() {
            let isDark = VaneTheme.isDark(effectiveAppearance)
            let textColor = isSelectedTab ? VaneTheme.primaryText : VaneTheme.secondaryText
            attributedTitle = NSAttributedString(
                string: tab.title,
                attributes: [
                    .font: VaneTheme.tabFont,
                    .foregroundColor: textColor
                ]
            )

            if isSelectedTab {
                layer?.backgroundColor = VaneTheme.resolvedCGColor(VaneTheme.activeTabBackground, for: effectiveAppearance)
                layer?.borderColor = VaneTheme.resolvedCGColor(
                    isDark ? NSColor(white: 1.0, alpha: 0.14) : NSColor(white: 0.0, alpha: 0.09),
                    for: effectiveAppearance
                )
            } else {
                layer?.backgroundColor = NSColor.clear.cgColor
                layer?.borderColor = NSColor.clear.cgColor
            }
        }
    }
}

/// Compact header action button (Pin/Detach, Quit) with crisp icon rendering and active tint support.
@MainActor
public final class HeaderIconButton: NSButton {
    public var onClick: (() -> Void)?

    public override func makeBackingLayer() -> CALayer {
        let layer = super.makeBackingLayer()
        layer.contentsFormat = .RGBA8Uint
        return layer
    }

    public var isActive: Bool = false {
        didSet {
            if oldValue != isActive {
                updateVisualState()
            }
        }
    }

    private let normalSymbol: String
    private let activeSymbol: String
    private let activeTint: NSColor

    public init(
        symbolName: String,
        activeSymbolName: String? = nil,
        activeTint: NSColor = VaneTheme.cpuAccent,
        toolTip: String
    ) {
        self.normalSymbol = symbolName
        self.activeSymbol = activeSymbolName ?? symbolName
        self.activeTint = activeTint
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isBordered = false
        bezelStyle = .regularSquare
        setButtonType(.momentaryChange)
        imagePosition = .imageOnly
        self.toolTip = toolTip
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.borderWidth = 0.5
        target = self
        action = #selector(handleClick)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 24),
            heightAnchor.constraint(equalToConstant: 24)
        ])
        updateVisualState()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    @objc private func handleClick() {
        onClick?()
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateVisualState()
    }

    private func updateVisualState() {
        let name = isActive ? activeSymbol : normalSymbol
        let config = NSImage.SymbolConfiguration(pointSize: 11.5, weight: .semibold)
        image = NSImage(systemSymbolName: name, accessibilityDescription: toolTip)?.withSymbolConfiguration(config)
        contentTintColor = isActive ? activeTint : VaneTheme.secondaryText

        if isActive {
            let isDark = VaneTheme.isDark(effectiveAppearance)
            layer?.backgroundColor = VaneTheme.resolvedCGColor(
                activeTint.withAlphaComponent(isDark ? 0.18 : 0.14),
                for: effectiveAppearance
            )
            layer?.borderColor = VaneTheme.resolvedCGColor(
                activeTint.withAlphaComponent(isDark ? 0.35 : 0.28),
                for: effectiveAppearance
            )
        } else {
            layer?.backgroundColor = VaneTheme.resolvedCGColor(VaneTheme.controlWell, for: effectiveAppearance)
            layer?.borderColor = VaneTheme.resolvedCGColor(VaneTheme.divider, for: effectiveAppearance)
        }
    }
}
