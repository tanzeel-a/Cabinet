import AppKit
import CabinetCore

/// Windows-style address bar.
///
/// Shows the path as clickable breadcrumbs; each "›" opens a menu of that folder's
/// sub-folders. Clicking empty space (or ⌘L) turns it into an editable path box:
/// type or paste a path, press Return. Tab completes folder names, Esc cancels.
final class AddressBar: NSView, NSTextFieldDelegate, NSMenuDelegate {
    /// Called with the text the user typed and confirmed with Return.
    var onSubmitText: ((String) -> Void)?
    /// Called when a breadcrumb or a sub-folder menu item is chosen.
    var onSelectURL: ((URL) -> Void)?
    /// Called when editing ends, so the owner can put focus back on the file list.
    var onFinishEditing: (() -> Void)?

    private(set) var url = URL(fileURLWithPath: NSHomeDirectory())
    private(set) var isEditing = false

    private let iconView = NSImageView()
    private let textField = NSTextField()
    private var crumbButtons: [HoverButton] = []
    private var chevronButtons: [HoverButton] = []
    private var crumbURLs: [URL] = []
    private let overflowButton = HoverButton(title: "", symbol: "chevron.left.2", target: nil, action: nil)
    private let overflowMenu = NSMenu()

    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.borderWidth = 1

        iconView.imageScaling = .scaleProportionallyUpOrDown
        addSubview(iconView)

        textField.isBordered = false
        textField.drawsBackground = false
        textField.focusRingType = .none
        textField.font = .systemFont(ofSize: 13)
        textField.usesSingleLineMode = true
        textField.cell?.isScrollable = true
        textField.cell?.wraps = false
        textField.delegate = self
        textField.isHidden = true
        addSubview(textField)

        overflowButton.fixedHeight = 24
        overflowButton.image = NSImage.symbol("chevron.left.2", size: 9, weight: .semibold)
        overflowButton.dropDownMenu = overflowMenu
        overflowButton.translatesAutoresizingMaskIntoConstraints = true
        overflowButton.toolTip = "Show hidden path parts"
        addSubview(overflowButton)

        heightAnchor.constraint(equalToConstant: 30).isActive = true
        updateColors()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
            layer?.borderColor = (isEditing ? NSColor.controlAccentColor : NSColor.separatorColor).cgColor
            layer?.borderWidth = isEditing ? 2 : 1
        }
    }

    // MARK: - Breadcrumbs

    func setURL(_ newURL: URL) {
        url = newURL
        iconView.image = IconProvider.shared.icon(forPath: newURL.path, size: 16)
        rebuildCrumbs()
        if isEditing { textField.stringValue = newURL.path }
    }

    /// Ancestors to show: start at the home folder when inside it (like Windows starts at
    /// "This PC"), otherwise at the volume root.
    private func pathChain(for url: URL) -> [URL] {
        var chain: [URL] = []
        var current = url.standardizedFileURL
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        let insideHome = current.path == home || current.path.hasPrefix(home + "/")
        while true {
            chain.insert(current, at: 0)
            if insideHome && current.path == home { break }
            let isVolumeRoot = (try? current.resourceValues(forKeys: [.isVolumeKey]).isVolume) ?? false
            if current.path == "/" || isVolumeRoot { break }
            current = current.deletingLastPathComponent()
        }
        return chain
    }

    private func rebuildCrumbs() {
        crumbButtons.forEach { $0.removeFromSuperview() }
        chevronButtons.forEach { $0.removeFromSuperview() }
        crumbButtons = []
        chevronButtons = []
        crumbURLs = pathChain(for: url)

        for (index, crumbURL) in crumbURLs.enumerated() {
            let button = HoverButton(title: "", symbol: nil, target: self, action: #selector(crumbClicked(_:)))
            button.title = PlaceNames.displayName(crumbURL)
            button.attributedTitle = NSAttributedString(string: button.title, attributes: [
                .font: NSFont.systemFont(ofSize: 13),
                .foregroundColor: NSColor.labelColor,
            ])
            button.imagePosition = .noImage
            button.horizontalPadding = 5
            button.fixedHeight = 24
            button.tag = index
            button.translatesAutoresizingMaskIntoConstraints = true
            addSubview(button)
            crumbButtons.append(button)

            let chevron = HoverButton(title: "", symbol: nil, target: nil, action: nil)
            chevron.image = NSImage.symbol("chevron.right", size: 9, weight: .semibold)
            chevron.contentTintColor = .secondaryLabelColor
            chevron.fixedHeight = 24
            chevron.translatesAutoresizingMaskIntoConstraints = true
            chevron.toolTip = "Folders in \(button.title)"
            let menu = FolderMenu(folder: crumbURL)
            menu.highlighted = index + 1 < crumbURLs.count ? crumbURLs[index + 1] : nil
            menu.delegate = self
            chevron.dropDownMenu = menu
            addSubview(chevron)
            chevronButtons.append(chevron)
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        iconView.frame = NSRect(x: 9, y: (h - 16) / 2, width: 16, height: 16)
        textField.frame = NSRect(x: 32, y: (h - 18) / 2, width: bounds.width - 40, height: 18)

        let startX: CGFloat = 30
        let available = bounds.width - startX - 6
        let chevronWidth: CGFloat = 16
        let widths = crumbButtons.map { $0.intrinsicContentSize.width }

        // Fit as many trailing crumbs as possible; the rest go in the « menu.
        var firstVisible = crumbButtons.count
        var used: CGFloat = 0
        let overflowWidth: CGFloat = 24
        for i in stride(from: crumbButtons.count - 1, through: 0, by: -1) {
            let w = widths[i] + chevronWidth
            let reserve: CGFloat = i > 0 ? overflowWidth : 0
            if used + w + reserve > available && i != crumbButtons.count - 1 { break }
            used += w
            firstVisible = i
        }

        var x = startX
        overflowMenu.removeAllItems()
        if firstVisible > 0 && !isEditing {
            overflowButton.isHidden = false
            overflowButton.frame = NSRect(x: x, y: (h - 24) / 2, width: 22, height: 24)
            x += overflowWidth
            for i in stride(from: firstVisible - 1, through: 0, by: -1) {
                let item = NSMenuItem(title: PlaceNames.displayName(crumbURLs[i]), action: #selector(menuFolderChosen(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = crumbURLs[i]
                item.image = IconProvider.shared.icon(forPath: crumbURLs[i].path, size: 16)
                overflowMenu.addItem(item)
            }
        } else {
            overflowButton.isHidden = true
        }

        for (i, button) in crumbButtons.enumerated() {
            let chevron = chevronButtons[i]
            let visible = i >= firstVisible && !isEditing
            button.isHidden = !visible
            chevron.isHidden = !visible
            guard visible else { continue }
            let w = min(widths[i], max(40, available - (x - startX) - chevronWidth))
            button.frame = NSRect(x: x, y: (h - 24) / 2, width: w, height: 24)
            x += w
            chevron.frame = NSRect(x: x, y: (h - 24) / 2, width: chevronWidth, height: 24)
            x += chevronWidth
        }
    }

    @objc private func crumbClicked(_ sender: NSButton) {
        guard crumbURLs.indices.contains(sender.tag) else { return }
        onSelectURL?(crumbURLs[sender.tag])
    }

    @objc private func menuFolderChosen(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { onSelectURL?(url) }
    }

    /// Lists sub-folders lazily, only when a › menu is opened.
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let menu = menu as? FolderMenu else { return }
        menu.removeAllItems()
        let folders = DirectoryLoader.subfolders(of: menu.folder, includeHidden: Settings.shared.showHidden)
        if folders.isEmpty {
            let empty = NSMenuItem(title: "No folders", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
            return
        }
        let folderIcon = IconProvider.shared.typeIcon(for: FileItem(path: "/", name: "", isDirectory: true, isPackage: false, isSymlink: false, isAlias: false, isHidden: false, size: 0, modified: nil, created: nil, contentType: .folder))
        for folder in folders.prefix(1000) {
            let item = NSMenuItem(title: folder.lastPathComponent, action: #selector(menuFolderChosen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = folder
            item.image = folderIcon
            if folder.path == menu.highlighted?.path {
                item.attributedTitle = NSAttributedString(string: folder.lastPathComponent, attributes: [.font: NSFont.boldSystemFont(ofSize: 13)])
            }
            menu.addItem(item)
        }
    }

    // MARK: - Editing

    override func mouseDown(with event: NSEvent) {
        if !isEditing { beginEditing() }
    }

    func beginEditing() {
        isEditing = true
        textField.stringValue = url.path
        textField.isHidden = false
        needsLayout = true
        updateColors()
        window?.makeFirstResponder(textField)
        textField.currentEditor()?.selectAll(nil)
    }

    private func finishEditing() {
        guard isEditing else { return }
        isEditing = false
        textField.isHidden = true
        needsLayout = true
        updateColors()
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        finishEditing()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            let text = textView.string
            finishEditing()
            onFinishEditing?()
            onSubmitText?(text)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            finishEditing()
            onFinishEditing?()
            return true
        case #selector(NSResponder.insertTab(_:)):
            complete(textView)
            return true
        default:
            return false
        }
    }

    /// Tab completion of folder names, like a shell.
    private func complete(_ textView: NSTextView) {
        let typed = textView.string
        let expanded = (typed as NSString).expandingTildeInPath
        let dir: String
        let prefix: String
        if expanded.hasSuffix("/") {
            dir = expanded
            prefix = ""
        } else {
            dir = (expanded as NSString).deletingLastPathComponent
            prefix = (expanded as NSString).lastPathComponent
        }
        let names = DirectoryLoader.subfolders(of: URL(fileURLWithPath: dir.isEmpty ? "/" : dir), includeHidden: prefix.hasPrefix("."))
            .map(\.lastPathComponent)
            .filter { $0.lowercased().hasPrefix(prefix.lowercased()) }
        guard !names.isEmpty else { NSSound.beep(); return }

        var completion = names[0]
        if names.count == 1 {
            completion += "/"
        } else {
            for name in names.dropFirst() {
                while !name.lowercased().hasPrefix(completion.lowercased()) { completion.removeLast() }
            }
            if completion.count <= prefix.count { NSSound.beep() }
        }
        var result = dir.hasSuffix("/") ? dir + completion : dir + "/" + completion
        let home = NSHomeDirectory()
        if typed.hasPrefix("~") && result.hasPrefix(home) { result = "~" + result.dropFirst(home.count) }
        textView.string = result
        textView.setSelectedRange(NSRange(location: (result as NSString).length, length: 0))
    }
}

/// A menu that remembers which folder it lists.
final class FolderMenu: NSMenu {
    let folder: URL
    var highlighted: URL?

    init(folder: URL) {
        self.folder = folder
        super.init(title: "")
    }

    required init(coder: NSCoder) { fatalError() }
}
