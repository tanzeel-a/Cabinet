import AppKit
import CabinetCore
import Quartz

/// The "Details" view: a sortable, multi-select table of the current folder.
/// Owns drag & drop, inline rename, keyboard shortcuts and Quick Look.
final class FileListController: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate,
    QLPreviewPanelDataSource, QLPreviewPanelDelegate, NSMenuDelegate {
    weak var browser: BrowserViewController?

    let tableView = FileTableView()
    let scrollView = NSScrollView()

    private(set) var items: [FileItem] = []
    private var rowByPath: [String: Int] = [:]
    private var renaming: (item: FileItem, field: NSTextField, cancelled: Bool)?
    private var settingSortDescriptors = false

    var isRenaming: Bool { renaming != nil }

    var selectedItems: [FileItem] {
        tableView.selectedRowIndexes.compactMap { items.indices.contains($0) ? items[$0] : nil }
    }

    private static let optionalColumns: [SortColumn] = [.dateModified, .dateCreated, .kind, .size]

    override init() {
        super.init()
        tableView.controller = self

        func addColumn(_ column: SortColumn, width: CGFloat, minWidth: CGFloat, hidden: Bool = false) {
            let c = NSTableColumn(identifier: .init(column.rawValue))
            c.title = column.title
            c.width = width
            c.minWidth = minWidth
            c.isHidden = hidden
            c.sortDescriptorPrototype = NSSortDescriptor(key: column.rawValue, ascending: true)
            if column == .size { c.headerCell.alignment = .right }
            tableView.addTableColumn(c)
        }
        addColumn(.name, width: 320, minWidth: 120)
        addColumn(.location, width: 260, minWidth: 80, hidden: true)
        addColumn(.dateModified, width: 170, minWidth: 80)
        addColumn(.dateCreated, width: 170, minWidth: 80, hidden: true)
        addColumn(.kind, width: 160, minWidth: 60)
        addColumn(.size, width: 90, minWidth: 50)

        tableView.autosaveName = "CabinetFileList"
        tableView.autosaveTableColumns = true
        // The search-only "Folder" column is never restored as visible.
        tableView.tableColumn(withIdentifier: .init(SortColumn.location.rawValue))?.isHidden = true

        tableView.dataSource = self
        tableView.delegate = self
        tableView.style = .fullWidth
        tableView.rowHeight = 24
        tableView.intercellSpacing = NSSize(width: 6, height: 0)
        tableView.allowsMultipleSelection = true
        tableView.allowsEmptySelection = true
        tableView.allowsColumnReordering = true
        tableView.allowsColumnResizing = true
        tableView.allowsTypeSelect = true
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.gridStyleMask = []
        tableView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        tableView.target = self
        tableView.doubleAction = #selector(doubleClicked)
        tableView.registerForDraggedTypes([.fileURL])
        tableView.setDraggingSourceOperationMask([.copy, .move, .link, .generic], forLocal: false)
        tableView.setDraggingSourceOperationMask([.copy, .move, .generic], forLocal: true)
        tableView.draggingDestinationFeedbackStyle = .regular

        let headerMenu = NSMenu()
        headerMenu.delegate = self
        tableView.headerView?.menu = headerMenu

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        applySortIndicator(Settings.shared.sortOrder)
        NotificationCenter.default.addObserver(self, selector: #selector(clipboardChanged), name: FileClipboard.didChange, object: nil)
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    // MARK: - Content

    /// Replaces the listing. Keeps the current selection unless `selecting` is given.
    func setItems(_ newItems: [FileItem], selecting: [URL]? = nil, scrollToTop: Bool = false) {
        let previous = Set(selectedItems.map(\.path))
        items = newItems
        rowByPath = Dictionary(items.enumerated().map { ($1.path, $0) }, uniquingKeysWith: { a, _ in a })
        tableView.reloadData()

        var rows = IndexSet()
        if let selecting {
            var byName: [String: Int] = [:]
            for (i, item) in items.enumerated() where byName[item.name] == nil { byName[item.name] = i }
            for url in selecting {
                if let row = rowByPath[url.path] ?? byName[url.lastPathComponent] { rows.insert(row) }
            }
        } else {
            for path in previous { if let row = rowByPath[path] { rows.insert(row) } }
        }
        tableView.selectRowIndexes(rows, byExtendingSelection: false)

        if scrollToTop && !items.isEmpty {
            tableView.scrollRowToVisible(0)
        }
        if selecting != nil, let first = rows.first {
            tableView.scrollRowToVisible(first)
        }
    }

    func row(for url: URL) -> Int? { rowByPath[url.path] }

    func select(_ urls: [URL]) {
        let rows = IndexSet(urls.compactMap { rowByPath[$0.path] })
        tableView.selectRowIndexes(rows, byExtendingSelection: false)
        if let first = rows.first { tableView.scrollRowToVisible(first) }
    }

    /// Folder the current search started from; the Folder column is shown relative to it.
    private var searchRoot: URL?

    func setSearchMode(_ on: Bool, root: URL? = nil) {
        searchRoot = on ? root : nil
        tableView.tableColumn(withIdentifier: .init(SortColumn.location.rawValue))?.isHidden = !on
    }

    private func locationText(for item: FileItem) -> String {
        let parent = item.url.deletingLastPathComponent().path
        guard let root = searchRoot?.path else { return (parent as NSString).abbreviatingWithTildeInPath }
        let rootName = PlaceNames.displayName(searchRoot!)
        if parent == root { return rootName }
        let prefix = root.hasSuffix("/") ? root : root + "/"
        guard parent.hasPrefix(prefix) else { return (parent as NSString).abbreviatingWithTildeInPath }
        return rootName + "/" + parent.dropFirst(prefix.count)
    }

    func applySortIndicator(_ order: FileSortOrder) {
        settingSortDescriptors = true
        tableView.sortDescriptors = [NSSortDescriptor(key: order.column.rawValue, ascending: order.ascending)]
        settingSortDescriptors = false
    }

    @objc private func clipboardChanged() {
        reloadVisibleRows()
    }

    func reloadVisibleRows() {
        let visible = tableView.rows(in: tableView.visibleRect)
        guard visible.length > 0 else { return }
        tableView.reloadData(forRowIndexes: IndexSet(integersIn: visible.location..<(visible.location + visible.length)),
                             columnIndexes: IndexSet(integersIn: 0..<tableView.numberOfColumns))
    }

    private func reloadRow(path: String) {
        guard let row = rowByPath[path], !isRenaming else { return }
        let col = tableView.column(withIdentifier: .init(SortColumn.name.rawValue))
        guard col >= 0 else { return }
        tableView.reloadData(forRowIndexes: [row], columnIndexes: [col])
    }

    static func displayName(_ item: FileItem) -> String {
        if !Settings.shared.showExtensions && !item.isFolder && !item.fileExtension.isEmpty {
            return item.nameWithoutExtension
        }
        return item.name
    }

    // MARK: - Table data

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let tableColumn, items.indices.contains(row) else { return nil }
        let item = items[row]
        let column = SortColumn(rawValue: tableColumn.identifier.rawValue) ?? .name
        let dimmed = item.isHidden || FileClipboard.shared.isMarkedCut(item.path)

        if column == .name {
            let cell = tableView.makeView(withIdentifier: NameCellView.identifier, owner: nil) as? NameCellView ?? NameCellView()
            cell.textField?.stringValue = Self.displayName(item)
            cell.textField?.isEditable = false
            let path = item.path
            cell.imageView?.image = IconProvider.shared.icon(for: item) { [weak self] _ in self?.reloadRow(path: path) }
            cell.alphaValue = dimmed ? 0.5 : 1
            return cell
        }

        let rightAligned = column == .size
        let id = NSUserInterfaceItemIdentifier(rightAligned ? "TextRight" : "TextLeft")
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? TextCellView ?? TextCellView(identifier: id, rightAligned: rightAligned)
        let text: String
        switch column {
        case .dateModified: text = Formatters.date(item.modified)
        case .dateCreated: text = Formatters.date(item.created)
        case .kind: text = TypeDescriptions.describe(item)
        case .size: text = item.isDirectory ? "" : Formatters.size(item.size)
        case .location: text = locationText(for: item)
        case .name: text = ""
        }
        cell.textField?.stringValue = text
        // Deep folders: keep the end of the path visible, and show the full path on hover.
        cell.textField?.lineBreakMode = column == .location ? .byTruncatingHead : .byTruncatingTail
        cell.toolTip = column == .location ? (item.url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath : nil
        cell.alphaValue = dimmed ? 0.5 : 1
        return cell
    }

    func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
        guard tableColumn?.identifier.rawValue == SortColumn.name.rawValue, items.indices.contains(row) else { return nil }
        return Self.displayName(items[row])
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard !settingSortDescriptors, let sd = tableView.sortDescriptors.first,
              let key = sd.key, let column = SortColumn(rawValue: key) else { return }
        var order = Settings.shared.sortOrder
        order.column = column
        order.ascending = sd.ascending
        Settings.shared.sortOrder = order
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        browser?.selectionDidChange()
        if QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible {
            panel.reloadData()
        }
    }

    @objc private func doubleClicked() {
        guard tableView.clickedRow >= 0 else { return }
        browser?.openItems(selectedItems)
    }

    // MARK: - Drag & drop

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard items.indices.contains(row) else { return nil }
        return items[row].url as NSURL
    }

    private func dropDestination(row: Int, operation: NSTableView.DropOperation) -> URL? {
        if operation == .on, items.indices.contains(row), items[row].isFolder {
            return items[row].url
        }
        return browser?.dropTargetFolder
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        let urls = DragSupport.fileURLs(from: info)
        guard !urls.isEmpty else { return [] }
        let onFolder = dropOperation == .on && items.indices.contains(row) && items[row].isFolder
        if !onFolder {
            // Dropping anywhere that isn't a folder means "into this folder": highlight the whole list.
            tableView.setDropRow(-1, dropOperation: .on)
        }
        guard let dest = dropDestination(row: onFolder ? row : -1, operation: onFolder ? .on : .above) else { return [] }
        return DragSupport.operation(for: info, sources: urls, destination: dest)
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        let urls = DragSupport.fileURLs(from: info)
        guard let dest = dropDestination(row: row, operation: dropOperation), let browser else { return false }
        let op = DragSupport.operation(for: info, sources: urls, destination: dest)
        guard !op.isEmpty else { return false }
        browser.operations.transfer(urls, to: dest, mode: op == .copy ? .copy : .move)
        return true
    }

    // MARK: - Rename

    func beginRename(_ item: FileItem) {
        guard let row = rowByPath[item.path] else { return }
        let col = tableView.column(withIdentifier: .init(SortColumn.name.rawValue))
        guard col >= 0 else { return }
        tableView.selectRowIndexes([row], byExtendingSelection: false)
        tableView.scrollRowToVisible(row)
        guard let cell = tableView.view(atColumn: col, row: row, makeIfNecessary: true) as? NameCellView,
              let field = cell.textField else { return }

        let hideExtension = !Settings.shared.showExtensions && !item.isFolder
        field.stringValue = hideExtension ? item.nameWithoutExtension : item.name
        field.isEditable = true
        field.isSelectable = true
        field.delegate = self
        renaming = (item, field, false)
        tableView.window?.makeFirstResponder(field)
        if let editor = field.currentEditor() {
            // Like Windows: select the name but not the extension.
            let length = (item.isFolder || hideExtension) ? (field.stringValue as NSString).length
                : (item.nameWithoutExtension as NSString).length
            editor.selectedRange = NSRange(location: 0, length: length)
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard renaming != nil, control === renaming?.field else { return false }
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            renaming?.cancelled = true
            tableView.window?.makeFirstResponder(tableView)
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let r = renaming, (notification.object as? NSTextField) === r.field else { return }
        renaming = nil
        r.field.isEditable = false
        r.field.isSelectable = false
        var newName = r.field.stringValue
        if !Settings.shared.showExtensions && !r.item.isFolder { newName += r.item.fileExtension }
        r.field.stringValue = Self.displayName(r.item)

        if let window = tableView.window, window.firstResponder === window || window.firstResponder == nil {
            window.makeFirstResponder(tableView)
        }
        if !r.cancelled && newName != r.item.name {
            browser?.rename(r.item, to: newName)
        }
        browser?.renameDidEnd()
    }

    // MARK: - Keyboard

    /// Windows-style keys. Returns true when handled.
    func handleKey(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .option, .shift, .control])
        guard let browser else { return false }
        switch event.keyCode {
        case 36, 76: // Return, Enter → open
            guard mods.isEmpty || mods == .command else { return false }
            browser.openItems(selectedItems)
            return true
        case 51: // Backspace → back (⌘⌫ is Move to Trash, handled by the menu)
            guard mods.isEmpty else { return false }
            browser.goBack(nil)
            return true
        case 117: // Forward delete → Trash; Shift+Delete → delete permanently
            if mods == .shift { browser.deletePermanently(nil) } else if mods.isEmpty { browser.moveToTrash(nil) } else { return false }
            return true
        case 49: // Space → Quick Look
            guard mods.isEmpty else { return false }
            toggleQuickLook()
            return true
        case 125 where mods == .command: // ⌘↓ → open
            browser.openItems(selectedItems)
            return true
        case 126 where mods == .option: // ⌥↑ → up
            browser.goUp(nil)
            return true
        case 123 where mods == .option: // ⌥← → back
            browser.goBack(nil)
            return true
        case 124 where mods == .option: // ⌥→ → forward
            browser.goForward(nil)
            return true
        case 115: // Home
            guard !items.isEmpty else { return true }
            tableView.selectRowIndexes([0], byExtendingSelection: mods == .shift)
            tableView.scrollRowToVisible(0)
            return true
        case 119: // End
            guard !items.isEmpty else { return true }
            tableView.selectRowIndexes([items.count - 1], byExtendingSelection: mods == .shift)
            tableView.scrollRowToVisible(items.count - 1)
            return true
        case 53: // Esc cancels a pending Cut
            if FileClipboard.shared.isCut { FileClipboard.shared.cancelCut(); return true }
            return false
        default:
            return false
        }
    }

    // MARK: - Quick Look

    func toggleQuickLook() {
        guard let panel = QLPreviewPanel.shared() else { return }
        if QLPreviewPanel.sharedPreviewPanelExists() && panel.isVisible {
            panel.orderOut(nil)
        } else if !selectedItems.isEmpty {
            panel.makeKeyAndOrderFront(nil)
        }
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        selectedItems.count
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        let selected = selectedItems
        guard selected.indices.contains(index) else { return nil }
        return selected[index].url as NSURL
    }

    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard event.type == .keyDown else { return false }
        tableView.keyDown(with: event)
        return true
    }

    func previewPanel(_ panel: QLPreviewPanel!, sourceFrameOnScreenFor item: QLPreviewItem!) -> NSRect {
        guard let url = item.previewItemURL, let row = rowByPath[url.path], let window = tableView.window else { return .zero }
        let col = tableView.column(withIdentifier: .init(SortColumn.name.rawValue))
        guard col >= 0, let cell = tableView.view(atColumn: col, row: row, makeIfNecessary: false) as? NameCellView,
              let iconView = cell.imageView else { return .zero }
        let rect = iconView.convert(iconView.bounds, to: nil)
        guard tableView.visibleRect.intersects(tableView.convert(rect, from: nil)) else { return .zero }
        return window.convertToScreen(rect)
    }

    // MARK: - Header menu (show/hide columns)

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for column in Self.optionalColumns {
            guard let tc = tableView.tableColumn(withIdentifier: .init(column.rawValue)) else { continue }
            let item = NSMenuItem(title: column.title, action: #selector(toggleColumn(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = column.rawValue
            item.state = tc.isHidden ? .off : .on
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let fit = NSMenuItem(title: "Size All Columns to Fit", action: #selector(sizeColumnsToFit), keyEquivalent: "")
        fit.target = self
        menu.addItem(fit)
    }

    @objc private func toggleColumn(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
              let tc = tableView.tableColumn(withIdentifier: .init(id)) else { return }
        tc.isHidden.toggle()
    }

    @objc private func sizeColumnsToFit() {
        tableView.sizeToFit()
    }
}

/// Table subclass that routes keys and right-clicks to the controller, and takes part
/// in Quick Look's responder-chain protocol.
final class FileTableView: NSTableView {
    weak var controller: FileListController?

    override func keyDown(with event: NSEvent) {
        if controller?.handleKey(event) == true { return }
        super.keyDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let row = self.row(at: point)
        if row >= 0 {
            if !selectedRowIndexes.contains(row) {
                selectRowIndexes([row], byExtendingSelection: false)
            }
        } else {
            deselectAll(nil)
        }
        window?.makeFirstResponder(self)
        return controller?.browser?.contextMenu()
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = controller
        panel.delegate = controller
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
    }
}

final class NameCellView: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("NameCell")

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        let iv = NSImageView()
        iv.imageScaling = .scaleProportionallyUpOrDown
        iv.translatesAutoresizingMaskIntoConstraints = false
        let tf = NSTextField(labelWithString: "")
        tf.lineBreakMode = .byTruncatingMiddle
        tf.font = .systemFont(ofSize: 13)
        tf.cell?.isScrollable = true
        tf.cell?.wraps = false
        tf.translatesAutoresizingMaskIntoConstraints = false
        addSubview(iv)
        addSubview(tf)
        imageView = iv
        textField = tf
        NSLayoutConstraint.activate([
            iv.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            iv.centerYAnchor.constraint(equalTo: centerYAnchor),
            iv.widthAnchor.constraint(equalToConstant: 16),
            iv.heightAnchor.constraint(equalToConstant: 16),
            tf.leadingAnchor.constraint(equalTo: iv.trailingAnchor, constant: 6),
            tf.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            tf.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}

final class TextCellView: NSTableCellView {
    init(identifier: NSUserInterfaceItemIdentifier, rightAligned: Bool) {
        super.init(frame: .zero)
        self.identifier = identifier
        let tf = NSTextField(labelWithString: "")
        tf.font = .systemFont(ofSize: 12.5)
        tf.textColor = .secondaryLabelColor
        tf.lineBreakMode = .byTruncatingTail
        tf.alignment = rightAligned ? .right : .left
        tf.translatesAutoresizingMaskIntoConstraints = false
        addSubview(tf)
        textField = tf
        NSLayoutConstraint.activate([
            tf.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            tf.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            tf.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}
