import AppKit
import CabinetCore

/// "Copying 12 items to Documents" window with a progress bar, speed, time left and Cancel.
/// Only appears if the operation is still running after a short delay, so quick
/// operations never flash a window.
final class ProgressWindowController: NSWindowController, NSWindowDelegate {
    private static var active: Set<ProgressWindowController> = []

    private let transfer: FileTransfer
    private let verb: String
    private let destinationName: String
    private weak var parentWindow: NSWindow?

    private let titleLabel = NSTextField(labelWithString: "")
    private let nameLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let bar = NSProgressIndicator()
    private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)

    private var timer: Timer?
    private var finished = false
    private var samples: [(time: Date, bytes: Int64)] = []

    init(transfer: FileTransfer, mode: TransferMode, destination: URL, parent: NSWindow?) {
        self.transfer = transfer
        self.verb = mode == .copy ? "Copying" : "Moving"
        self.destinationName = PlaceNames.displayName(destination)
        self.parentWindow = parent

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 150),
                              styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.title = "\(verb) Files"
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        buildContent()
        Self.active.insert(self)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func buildContent() {
        guard let content = window?.contentView else { return }
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        nameLabel.font = .systemFont(ofSize: 12)
        nameLabel.textColor = .secondaryLabelColor
        nameLabel.lineBreakMode = .byTruncatingMiddle
        detailLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        detailLabel.textColor = .secondaryLabelColor
        bar.style = .bar
        bar.minValue = 0
        bar.maxValue = 1
        bar.isIndeterminate = true
        cancelButton.target = self
        cancelButton.action = #selector(cancelPressed)
        cancelButton.bezelStyle = .rounded
        cancelButton.keyEquivalent = "\u{1b}"

        let count = transfer.items.count
        titleLabel.stringValue = "\(verb) \(Formatters.items(count)) to “\(destinationName)”"

        let stack = NSStackView(views: [titleLabel, nameLabel, bar, detailLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        cancelButton.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        content.addSubview(cancelButton)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 18),
            bar.widthAnchor.constraint(equalTo: stack.widthAnchor),
            nameLabel.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor),
            cancelButton.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            cancelButton.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
        ])
    }

    func showAfterDelay(_ delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, !self.finished, let window = self.window else { return }
            if let parent = self.parentWindow {
                let pf = parent.frame
                window.setFrameOrigin(NSPoint(x: pf.midX - window.frame.width / 2, y: pf.midY - window.frame.height / 2))
            } else {
                window.center()
            }
            self.showWindow(nil)
            self.tick()
            self.timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in self?.tick() }
        }
    }

    func finish() {
        finished = true
        timer?.invalidate()
        timer = nil
        window?.orderOut(nil)
        Self.active.remove(self)
    }

    @objc private func cancelPressed() {
        transfer.cancel()
        cancelButton.isEnabled = false
        detailLabel.stringValue = "Cancelling…"
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        cancelPressed()
        return false
    }

    private func tick() {
        let s = transfer.progress.snapshot()
        nameLabel.stringValue = s.currentName
        guard !s.isCancelled else { return }
        if s.isPreparing {
            bar.isIndeterminate = true
            bar.startAnimation(nil)
            detailLabel.stringValue = "Preparing…"
            return
        }
        bar.stopAnimation(nil)
        bar.isIndeterminate = false
        bar.doubleValue = s.fraction

        let now = Date()
        samples.append((now, s.completedBytes))
        samples.removeAll { now.timeIntervalSince($0.time) > 3 }
        var text = s.totalBytes > 0
            ? "\(Formatters.size(s.completedBytes)) of \(Formatters.size(s.totalBytes))"
            : "\(Formatters.count(s.completedItems)) of \(Formatters.items(s.totalItems))"
        if let first = samples.first, now.timeIntervalSince(first.time) > 0.5 {
            let speed = Double(s.completedBytes - first.bytes) / now.timeIntervalSince(first.time)
            if speed > 0 {
                text += " — \(Formatters.size(Int64(speed)))/s"
                let remaining = Double(s.totalBytes - s.completedBytes) / speed
                if remaining > 1 { text += " — \(Self.timeLeft(remaining))" }
            }
        }
        detailLabel.stringValue = text
    }

    private static func timeLeft(_ seconds: Double) -> String {
        if seconds < 60 { return "about \(Int(seconds.rounded())) seconds left" }
        let minutes = Int((seconds / 60).rounded())
        if minutes < 60 { return "about \(minutes) minute\(minutes == 1 ? "" : "s") left" }
        let hours = Double(minutes) / 60
        return String(format: "about %.1f hours left", hours)
    }
}
