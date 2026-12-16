import AppKit
import CabinetCore

/// Windows-style Properties: type, location, size (computed in the background for
/// folders), size on disk, item counts and dates.
final class PropertiesWindowController: NSWindowController, NSWindowDelegate {
    private static var open: Set<PropertiesWindowController> = []

    private let urls: [URL]
    private var cancelled = false
    private let lock = NSLock()

    private let sizeValue = NSTextField(labelWithString: "Calculating…")
    private let diskValue = NSTextField(labelWithString: "Calculating…")
    private let containsValue = NSTextField(labelWithString: "Calculating…")

    static func show(for urls: [URL]) {
        guard !urls.isEmpty else { return }
        let controller = PropertiesWindowController(urls: urls)
        open.insert(controller)
        controller.window?.center()
        controller.showWindow(nil)
    }

    private init(urls: [URL]) {
        self.urls = urls
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 360),
                              styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        window.title = urls.count == 1 ? "\(urls[0].lastPathComponent) Properties" : "\(urls.count) Items Properties"
        build()
        measure()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func label(_ s: String) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.textColor = .secondaryLabelColor
        l.alignment = .right
        return l
    }

    private func value(_ s: String) -> NSTextField {
        let v = NSTextField(wrappingLabelWithString: s)
        v.isSelectable = true
        v.preferredMaxLayoutWidth = 280
        return v
    }

    private func build() {
        guard let content = window?.contentView else { return }
        let first = urls[0]
        let values = try? first.resourceValues(forKeys: [.localizedTypeDescriptionKey, .creationDateKey,
                                                         .contentModificationDateKey, .contentAccessDateKey, .isDirectoryKey])

        let icon = NSImageView(image: IconProvider.shared.icon(forPath: first.path, size: 48))
        icon.translatesAutoresizingMaskIntoConstraints = false
        let name = NSTextField(labelWithString: urls.count == 1 ? PlaceNames.displayName(first) : "\(urls.count) items")
        name.font = .systemFont(ofSize: 15, weight: .semibold)
        name.isSelectable = true
        name.lineBreakMode = .byTruncatingMiddle

        let header = NSStackView(views: [icon, name])
        header.spacing = 12
        header.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([icon.widthAnchor.constraint(equalToConstant: 48), icon.heightAnchor.constraint(equalToConstant: 48)])

        for v in [sizeValue, diskValue, containsValue] { v.isSelectable = true }
        var rows: [[NSView]] = []
        if urls.count == 1 {
            rows.append([label("Type:"), value(values?.localizedTypeDescription ?? "—")])
        }
        rows.append([label("Location:"), value(first.deletingLastPathComponent().path)])
        rows.append([label("Size:"), sizeValue])
        rows.append([label("Size on disk:"), diskValue])
        if urls.count > 1 || values?.isDirectory == true {
            rows.append([label("Contains:"), containsValue])
        }
        if urls.count == 1 {
            rows.append([label("Created:"), value(Formatters.longDate(values?.creationDate))])
            rows.append([label("Modified:"), value(Formatters.longDate(values?.contentModificationDate))])
            rows.append([label("Accessed:"), value(Formatters.longDate(values?.contentAccessDate))])
        }
        let grid = NSGridView(views: rows)
        grid.rowSpacing = 8
        grid.columnSpacing = 10
        grid.column(at: 0).xPlacement = .trailing
        grid.translatesAutoresizingMaskIntoConstraints = false

        let separator = HairlineView()
        content.addSubview(header)
        content.addSubview(separator)
        content.addSubview(grid)
        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            header.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -20),
            header.topAnchor.constraint(equalTo: content.topAnchor, constant: 18),
            separator.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            separator.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            separator.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 14),
            grid.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            grid.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -20),
            grid.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 14),
            grid.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -20),
        ])
    }

    private var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }

    private func measure() {
        let urls = self.urls
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            _ = FolderMeasurer.measure(urls, isCancelled: { self?.isCancelled ?? true }) { totals in
                DispatchQueue.main.async { self?.show(totals) }
            }
        }
    }

    private func show(_ t: FolderTotals) {
        let bytes = NumberFormatter.localizedString(from: NSNumber(value: t.bytes), number: .decimal)
        sizeValue.stringValue = "\(Formatters.size(t.bytes)) (\(bytes) bytes)"
        diskValue.stringValue = Formatters.size(t.bytesOnDisk)
        containsValue.stringValue = "\(Formatters.plural(t.files, "file")), \(Formatters.plural(t.folders, "folder"))"
    }

    func windowWillClose(_ notification: Notification) {
        lock.lock(); cancelled = true; lock.unlock()
        Self.open.remove(self)
    }
}

/// Hand-offs to other apps.
enum SystemActions {
    static func openInTerminal(_ folder: URL) {
        let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal")
            ?? URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        NSWorkspace.shared.open([folder], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
    }

    static func open(_ urls: [URL], with app: URL) {
        NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }

    static func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }
}
