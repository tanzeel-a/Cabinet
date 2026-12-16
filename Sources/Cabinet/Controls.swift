import AppKit
import CabinetCore

/// Flat button with a rounded hover highlight, like the Windows 11 command bar.
class HoverButton: NSButton {
    private var tracking: NSTrackingArea?
    private var hovering = false { didSet { updateBackground() } }
    var horizontalPadding: CGFloat = 8
    var fixedHeight: CGFloat = 28

    /// When set, clicking pops this menu up under the button instead of sending the action.
    var dropDownMenu: NSMenu?

    init(title: String, symbol: String?, target: AnyObject?, action: Selector?) {
        super.init(frame: .zero)
        self.title = title
        if let symbol { image = NSImage.symbol(symbol, size: 14) }
        self.target = target
        self.action = action
        isBordered = false
        bezelStyle = .regularSquare
        imagePosition = title.isEmpty ? .imageOnly : .imageLeading
        imageHugsTitle = true
        font = .systemFont(ofSize: 12.5)
        contentTintColor = .labelColor
        wantsLayer = true
        layer?.cornerRadius = 5
        setButtonType(.momentaryChange)
        translatesAutoresizingMaskIntoConstraints = false
        if !title.isEmpty { self.attributedTitle = NSAttributedString(string: " " + title, attributes: [.font: font!, .foregroundColor: NSColor.labelColor]) }
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Icon-only buttons have no title, so VoiceOver reads the tooltip (minus its shortcut) instead.
    override var toolTip: String? {
        didSet {
            guard title.isEmpty, let toolTip else { return }
            setAccessibilityLabel(toolTip.components(separatedBy: " (").first ?? toolTip)
        }
    }

    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        let width = imagePosition == .imageOnly ? max(fixedHeight + 4, base.width + horizontalPadding) : base.width + horizontalPadding * 2
        return NSSize(width: width, height: fixedHeight)
    }

    override var isEnabled: Bool {
        didSet {
            alphaValue = isEnabled ? 1 : 0.35
            if !isEnabled { hovering = false }
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { if isEnabled { hovering = true } }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        if let menu = dropDownMenu {
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.14).cgColor
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.height + 3), in: self)
            hovering = false
            updateBackground()
            return
        }
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.14).cgColor
        super.mouseDown(with: event)
        updateBackground()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBackground()
    }

    private func updateBackground() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = hovering ? NSColor.labelColor.withAlphaComponent(0.08).cgColor : NSColor.clear.cgColor
        }
    }
}

/// A thin vertical line between groups of buttons.
final class BarSeparator: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 1).isActive = true
        heightAnchor.constraint(equalToConstant: 20).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        bounds.fill()
    }
}

/// A full-width hairline.
final class HairlineView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 1).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        bounds.fill()
    }
}

/// Bottom bar: "12 items   3 items selected  4.2 MB" … "120 GB available".
final class StatusBar: NSView {
    let leftLabel = NSTextField(labelWithString: "")
    let rightLabel = NSTextField(labelWithString: "")
    let spinner = NSProgressIndicator()

    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        for label in [leftLabel, rightLabel] {
            label.font = .systemFont(ofSize: 11.5)
            label.textColor = .secondaryLabelColor
            label.lineBreakMode = .byTruncatingTail
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
        }
        leftLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.translatesAutoresizingMaskIntoConstraints = false
        addSubview(spinner)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 24),
            leftLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            leftLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            spinner.trailingAnchor.constraint(equalTo: rightLabel.leadingAnchor, constant: -6),
            spinner.centerYAnchor.constraint(equalTo: centerYAnchor),
            spinner.widthAnchor.constraint(equalToConstant: 14),
            spinner.heightAnchor.constraint(equalToConstant: 14),
            rightLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            rightLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            rightLabel.leadingAnchor.constraint(greaterThanOrEqualTo: leftLabel.trailingAnchor, constant: 30),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    var isBusy = false {
        didSet { isBusy ? spinner.startAnimation(nil) : spinner.stopAnimation(nil) }
    }
}

/// Centered message shown over the file list ("This folder is empty.", access errors).
final class EmptyStateView: NSView {
    let messageLabel = NSTextField(wrappingLabelWithString: "")
    let actionButton = NSButton(title: "", target: nil, action: nil)
    private let stack = NSStackView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        messageLabel.alignment = .center
        messageLabel.textColor = .secondaryLabelColor
        messageLabel.font = .systemFont(ofSize: 13)
        messageLabel.preferredMaxLayoutWidth = 380
        actionButton.bezelStyle = .rounded
        stack.orientation = .vertical
        stack.spacing = 12
        stack.addArrangedSubview(messageLabel)
        stack.addArrangedSubview(actionButton)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 60),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 400),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    // Let clicks fall through to the table (for the background context menu).
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === actionButton ? hit : nil
    }

    func show(_ message: String, button: String? = nil, target: AnyObject? = nil, action: Selector? = nil) {
        messageLabel.stringValue = message
        actionButton.isHidden = button == nil
        actionButton.title = button ?? ""
        actionButton.target = target
        actionButton.action = action
        isHidden = false
    }
}
