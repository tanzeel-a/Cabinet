import AppKit
import CabinetCore

/// A row in the navigation pane.
final class SidebarNode {
    enum Kind { case section, pinned, volume, folder }

    let kind: Kind
    let title: String
    let url: URL?
    var children: [SidebarNode]?   // nil = not loaded yet
    var isLoading = false
    var icon: NSImage?
    var isEjectable = false

    init(kind: Kind, title: String, url: URL?, children: [SidebarNode]? = nil) {
        self.kind = kind
        self.title = title
        self.url = url
        self.children = children
    }

    var isExpandable: Bool {
        kind == .section || children == nil || !(children?.isEmpty ?? true)
    }
}

/// Navigation pane: "Quick access" (pinned folders) and "This Mac" (drives), each a lazily
/// loaded folder tree. Folders can be dropped onto to copy/move files there.
final class SidebarController: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
    weak var browser: BrowserViewController?

    let outlineView = SidebarOutlineView()
    let scrollView = NSScrollView()
    let container = NSVisualEffectView()

    private var sections: [SidebarNode] = []
    private var syncingSelection = false

    override init() {
        super.init()
        let column = NSTableColumn(identifier: .init("main"))
        column.resizingMask = .autoresizingMask
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.headerView = nil
        outlineView.style = .sourceList
        outlineView.rowSizeStyle = .default
        outlineView.floatsGroupRows = false
        outlineView.indentationPerLevel = 12
        outlineView.autoresizesOutlineColumn = false
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.target = self
        outlineView.action = #selector(rowClicked)
        outlineView.registerForDraggedTypes([.fileURL])
        outlineView.controller = self

        let menu = NSMenu()
        menu.delegate = self
        outlineView.menu = menu

        scrollView.documentView = outlineView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        container.material = .sidebar
        container.blendingMode = .behindWindow
        container.state = .followsWindowActiveState
        container.addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: container.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])

        rebuild()
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            ws.addObserver(self, selector: #selector(volumesChanged), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged), name: Settings.didChange, object: nil)
    }

    deinit {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - Model

    private var pinnedPaths: [String] = []

    private func rebuild() {
        let pinned = Settings.shared.pinnedFolders
        pinnedPaths = pinned.map(\.path)
        let quick = SidebarNode(kind: .section, title: "Quick access", url: nil, children: pinned.map { url in
            let node = SidebarNode(kind: .pinned, title: PlaceNames.displayName(url), url: url)
            node.icon = IconProvider.shared.icon(forPath: url.path, size: 18)
            return node
        })
        let thisMac = SidebarNode(kind: .section, title: "This Mac", url: nil, children: volumeNodes())
        sections = [quick, thisMac]
        outlineView.reloadData()
        sections.forEach { outlineView.expandItem($0) }
        if let url = browser?.currentURL { highlight(url) }
    }

    private func volumeNodes() -> [SidebarNode] {
        let keys: [URLResourceKey] = [.volumeLocalizedNameKey, .volumeIsEjectableKey, .volumeIsRemovableKey, .volumeIsInternalKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        return urls.map { url in
            let values = try? url.resourceValues(forKeys: Set(keys))
            let node = SidebarNode(kind: .volume, title: values?.volumeLocalizedName ?? PlaceNames.displayName(url), url: url)
            node.icon = IconProvider.shared.icon(forPath: url.path, size: 18)
            node.isEjectable = (values?.volumeIsEjectable ?? false) || (values?.volumeIsRemovable ?? false) || !(values?.volumeIsInternal ?? true)
            return node
        }
    }

    @objc private func volumesChanged() { rebuild() }

    @objc private func settingsChanged() {
        if Settings.shared.pinnedFolders.map(\.path) != pinnedPaths { rebuild() }
    }

    private func loadChildren(of node: SidebarNode) {
        guard node.children == nil, !node.isLoading, let url = node.url else { return }
        node.isLoading = true
        let showHidden = Settings.shared.showHidden
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let folders = DirectoryLoader.subfolders(of: url, includeHidden: showHidden)
            DispatchQueue.main.async {
                guard let self else { return }
                node.isLoading = false
                node.children = folders.map { SidebarNode(kind: .folder, title: $0.lastPathComponent, url: $0) }
                self.outlineView.reloadItem(node, reloadChildren: true)
                if !folders.isEmpty { self.outlineView.expandItem(node) }
                if let url = self.browser?.currentURL { self.highlight(url) }
            }
        }
    }

    /// Selects the row for `url` if it's visible, without navigating.
    func highlight(_ url: URL) {
        syncingSelection = true
        defer { syncingSelection = false }
        let path = url.standardizedFileURL.path
        for row in 0..<outlineView.numberOfRows {
            if let node = outlineView.item(atRow: row) as? SidebarNode, node.url?.standardizedFileURL.path == path {
                outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                return
            }
        }
        outlineView.deselectAll(nil)
    }

    // MARK: - Data source

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let node = item as? SidebarNode else { return sections.count }
        return node.children?.count ?? 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let node = item as? SidebarNode else { return sections[index] }
        return node.children![index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? SidebarNode)?.isExpandable ?? false
    }

    func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool {
        (item as? SidebarNode)?.kind == .section
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        (item as? SidebarNode)?.kind != .section
    }

    func outlineViewItemWillExpand(_ notification: Notification) {
        if let node = notification.userInfo?["NSObject"] as? SidebarNode { loadChildren(of: node) }
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? SidebarNode else { return nil }
        if node.kind == .section {
            let cell = outlineView.makeView(withIdentifier: .init("Header"), owner: nil) as? NSTableCellView ?? {
                let c = NSTableCellView()
                c.identifier = .init("Header")
                let tf = NSTextField(labelWithString: "")
                tf.font = .systemFont(ofSize: 11, weight: .semibold)
                tf.textColor = .secondaryLabelColor
                tf.translatesAutoresizingMaskIntoConstraints = false
                c.addSubview(tf)
                c.textField = tf
                NSLayoutConstraint.activate([
                    tf.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 2),
                    tf.centerYAnchor.constraint(equalTo: c.centerYAnchor),
                ])
                return c
            }()
            cell.textField?.stringValue = node.title
            return cell
        }
        let cell = outlineView.makeView(withIdentifier: .init("Item"), owner: nil) as? NSTableCellView ?? {
            let c = NSTableCellView()
            c.identifier = .init("Item")
            let iv = NSImageView()
            iv.imageScaling = .scaleProportionallyUpOrDown
            iv.translatesAutoresizingMaskIntoConstraints = false
            let tf = NSTextField(labelWithString: "")
            tf.lineBreakMode = .byTruncatingTail
            tf.font = .systemFont(ofSize: 13)
            tf.translatesAutoresizingMaskIntoConstraints = false
            c.addSubview(iv)
            c.addSubview(tf)
            c.imageView = iv
            c.textField = tf
            NSLayoutConstraint.activate([
                iv.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 2),
                iv.centerYAnchor.constraint(equalTo: c.centerYAnchor),
                iv.widthAnchor.constraint(equalToConstant: 18),
                iv.heightAnchor.constraint(equalToConstant: 18),
                tf.leadingAnchor.constraint(equalTo: iv.trailingAnchor, constant: 6),
                tf.trailingAnchor.constraint(lessThanOrEqualTo: c.trailingAnchor, constant: -2),
                tf.centerYAnchor.constraint(equalTo: c.centerYAnchor),
            ])
            return c
        }()
        cell.textField?.stringValue = node.title
        if node.icon == nil, let url = node.url {
            node.icon = IconProvider.shared.icon(forPath: url.path, size: 18)
        }
        cell.imageView?.image = node.icon
        cell.toolTip = node.url?.path
        return cell
    }

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        (item as? SidebarNode)?.kind == .section ? 26 : 26
    }

    // MARK: - Navigation

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !syncingSelection else { return }
        navigateToSelected()
    }

    @objc private func rowClicked() {
        let row = outlineView.clickedRow
        guard row >= 0, outlineView.selectedRow == row else { return }
        navigateToSelected()
    }

    private func navigateToSelected() {
        guard let node = outlineView.item(atRow: outlineView.selectedRow) as? SidebarNode, let url = node.url else { return }
        if url.standardizedFileURL.path != browser?.currentURL.standardizedFileURL.path {
            browser?.navigate(to: url)
        }
    }

    // MARK: - Drag & drop

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        guard let node = item as? SidebarNode, node.kind != .section, let dest = node.url,
              index == NSOutlineViewDropOnItemIndex else { return [] }
        let urls = DragSupport.fileURLs(from: info)
        return DragSupport.operation(for: info, sources: urls, destination: dest)
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        guard let node = item as? SidebarNode, let dest = node.url, let browser else { return false }
        let urls = DragSupport.fileURLs(from: info)
        let op = DragSupport.operation(for: info, sources: urls, destination: dest)
        guard !op.isEmpty else { return false }
        browser.operations.transfer(urls, to: dest, mode: op == .copy ? .copy : .move)
        return true
    }

    // MARK: - Context menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = outlineView.clickedRow
        guard row >= 0, let node = outlineView.item(atRow: row) as? SidebarNode, let url = node.url else { return }

        func add(_ title: String, _ action: Selector, _ object: Any? = url) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = object
            menu.addItem(item)
        }
        add("Open", #selector(menuOpen(_:)))
        add("Open in New Tab", #selector(menuOpenInNewTab(_:)))
        add("Open in New Window", #selector(menuOpenInNewWindow(_:)))
        menu.addItem(.separator())
        if Settings.shared.isPinned(url) {
            add("Unpin from Quick access", #selector(menuUnpin(_:)))
            if node.kind == .pinned {
                add("Move Up", #selector(menuMoveUp(_:)))
                add("Move Down", #selector(menuMoveDown(_:)))
            }
        } else {
            add("Pin to Quick access", #selector(menuPin(_:)))
        }
        if node.kind == .pinned {
            add("Reset Quick access", #selector(menuResetPinned(_:)))
        }
        menu.addItem(.separator())
        add("Show in Finder", #selector(menuShowInFinder(_:)))
        add("Open in Terminal", #selector(menuOpenInTerminal(_:)))
        add("Copy Path", #selector(menuCopyPath(_:)))
        add("Properties", #selector(menuProperties(_:)))
        if node.kind == .volume && node.isEjectable {
            menu.addItem(.separator())
            add("Eject “\(node.title)”", #selector(menuEject(_:)))
        }
    }

    @objc private func menuOpen(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { browser?.navigate(to: url) }
    }

    @objc private func menuOpenInNewTab(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL, let window = browser?.view.window {
            AppDelegate.shared.openTab(at: url, in: window)
        }
    }

    @objc private func menuOpenInNewWindow(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { AppDelegate.shared.openWindow(at: url) }
    }

    @objc private func menuPin(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { Settings.shared.pin(url) }
    }

    @objc private func menuUnpin(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { Settings.shared.unpin(url) }
    }

    @objc private func menuResetPinned(_ sender: NSMenuItem) {
        Settings.shared.pinnedFolders = Settings.defaultPinned
    }

    private func movePinned(_ url: URL, by offset: Int) {
        var list = Settings.shared.pinnedFolders
        guard let i = list.firstIndex(where: { $0.path == url.path }) else { return }
        let j = i + offset
        guard list.indices.contains(j) else { return }
        list.swapAt(i, j)
        Settings.shared.pinnedFolders = list
    }

    @objc private func menuMoveUp(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { movePinned(url, by: -1) }
    }

    @objc private func menuMoveDown(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { movePinned(url, by: 1) }
    }

    @objc private func menuShowInFinder(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    @objc private func menuOpenInTerminal(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { SystemActions.openInTerminal(url) }
    }

    @objc private func menuCopyPath(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { FileClipboard.shared.copyPaths([url]) }
    }

    @objc private func menuProperties(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { PropertiesWindowController.show(for: [url]) }
    }

    @objc private func menuEject(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        if browser?.currentURL.path.hasPrefix(url.path) == true {
            browser?.navigate(to: FileManager.default.homeDirectoryForCurrentUser)
        }
        DispatchQueue.global().async {
            do {
                try NSWorkspace.shared.unmountAndEjectDevice(at: url)
            } catch {
                DispatchQueue.main.async { NSAlert(error: error).runModal() }
            }
        }
    }
}

final class SidebarOutlineView: NSOutlineView {
    weak var controller: SidebarController?

    // Keep keyboard focus behaviour simple: Return opens, arrows move.
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 {
            if let node = item(atRow: selectedRow) as? SidebarNode, let url = node.url {
                controller?.browser?.navigate(to: url)
                controller?.browser?.focusFileList()
            }
            return
        }
        super.keyDown(with: event)
    }
}

/// Shared drag-and-drop rules: Option forces copy, Command forces move, otherwise move
/// within a drive and copy across drives — the same as Windows Explorer and Finder.
enum DragSupport {
    static func fileURLs(from info: NSDraggingInfo) -> [URL] {
        (info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    static func operation(for info: NSDraggingInfo, sources: [URL], destination: URL) -> NSDragOperation {
        guard !sources.isEmpty else { return [] }
        let destPath = destination.standardizedFileURL.path
        // Can't drop a folder onto itself or into its own subfolder.
        for src in sources {
            let p = src.standardizedFileURL.path
            if destPath == p || destPath.hasPrefix(p + "/") { return [] }
        }
        let mask = info.draggingSourceOperationMask
        let allInDestination = sources.allSatisfy { $0.deletingLastPathComponent().standardizedFileURL.path == destPath }
        if mask == .copy { return .copy }
        if mask == .generic || mask == .move { return allInDestination ? [] : .move }
        let sameVolume = sources.allSatisfy { FileTransfer.sameVolume($0, destination) }
        if sameVolume {
            if allInDestination { return [] }
            return mask.contains(.move) || mask.contains(.generic) ? .move : .copy
        }
        return mask.contains(.copy) ? .copy : []
    }
}
