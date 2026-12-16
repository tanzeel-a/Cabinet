import AppKit
import CabinetCore

/// Every command the browser understands. The menu bar, command bar, keyboard and
/// right-click menus all funnel into these.
extension BrowserViewController: NSMenuItemValidation {

    // MARK: - Clipboard

    @objc func cut(_ sender: Any?) {
        let urls = selectedURLs
        guard !urls.isEmpty else { return }
        FileClipboard.shared.cut(urls)
    }

    @objc func copy(_ sender: Any?) {
        let urls = selectedURLs
        guard !urls.isEmpty else { return }
        FileClipboard.shared.copy(urls)
    }

    @objc func paste(_ sender: Any?) {
        pasteFiles(into: currentURL)
    }

    @objc func pasteIntoFolder(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        pasteFiles(into: url)
    }

    private func pasteFiles(into folder: URL) {
        let clipboard = FileClipboard.shared
        let urls = clipboard.fileURLs()
        guard !urls.isEmpty else { return }
        let isCut = clipboard.isCut
        operations.transfer(urls, to: folder, mode: isCut ? .move : .copy, fromCut: isCut)
    }

    @objc func copyPath(_ sender: Any?) {
        FileClipboard.shared.copyPaths(selectedOrCurrent)
    }

    // MARK: - Create, rename, delete

    @objc func newFolder(_ sender: Any?) {
        guard !isSearching else { return }
        if let url = operations.newFolder(in: currentURL) { startRenaming(url) }
    }

    @objc func newTextDocument(_ sender: Any?) {
        guard !isSearching else { return }
        if let url = operations.newTextDocument(in: currentURL) { startRenaming(url) }
    }

    @objc func renameSelection(_ sender: Any?) {
        guard let item = fileList.selectedItems.first else { return }
        fileList.beginRename(item)
    }

    @objc func moveToTrash(_ sender: Any?) {
        operations.trash(selectedURLs)
    }

    @objc func deletePermanently(_ sender: Any?) {
        operations.deletePermanently(selectedURLs)
    }

    @objc func duplicate(_ sender: Any?) {
        // Each copy goes next to its original (matters in search results).
        let groups = Dictionary(grouping: selectedURLs) { $0.deletingLastPathComponent() }
        for (folder, urls) in groups {
            operations.transfer(urls, to: folder, mode: .copy)
        }
    }

    @objc func compress(_ sender: Any?) {
        operations.compress(selectedURLs)
    }

    @objc func extract(_ sender: Any?) {
        guard let zip = selectedURLs.first else { return }
        operations.extract(zip)
    }

    // MARK: - Open

    @objc func openSelection(_ sender: Any?) {
        openItems(fileList.selectedItems)
    }

    @objc func openInNewTab(_ sender: Any?) {
        guard let window = view.window else { return }
        let folders = fileList.selectedItems.filter(\.isFolder).map(\.url)
        for url in folders.isEmpty ? [currentURL] : folders {
            AppDelegate.shared.openTab(at: url, in: window)
        }
    }

    @objc func openInNewWindow(_ sender: Any?) {
        let folders = fileList.selectedItems.filter(\.isFolder).map(\.url)
        for url in folders.isEmpty ? [currentURL] : folders {
            AppDelegate.shared.openWindow(at: url)
        }
    }

    @objc func openWithApp(_ sender: NSMenuItem) {
        guard let app = sender.representedObject as? URL else { return }
        SystemActions.open(selectedURLs, with: app)
    }

    @objc func openWithOther(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.prompt = "Open"
        panel.message = "Choose an app to open the selected items"
        let urls = selectedURLs
        panel.beginSheetModal(for: view.window!) { response in
            if response == .OK, let app = panel.url { SystemActions.open(urls, with: app) }
        }
    }

    @objc func showPackageContents(_ sender: Any?) {
        guard let item = fileList.selectedItems.first, item.isPackage else { return }
        navigate(to: item.url)
    }

    @objc func quickLook(_ sender: Any?) {
        fileList.toggleQuickLook()
    }

    @objc func showInFinder(_ sender: Any?) {
        NSWorkspace.shared.activateFileViewerSelecting(selectedOrCurrent)
    }

    @objc func openInTerminal(_ sender: Any?) {
        let selected = fileList.selectedItems
        if selected.count == 1, let item = selected.first {
            SystemActions.openInTerminal(item.isFolder ? item.url : item.url.deletingLastPathComponent())
        } else {
            SystemActions.openInTerminal(currentURL)
        }
    }

    @objc func showInEnclosingFolder(_ sender: Any?) {
        guard let item = fileList.selectedItems.first else { return }
        navigate(to: item.url.deletingLastPathComponent(), selecting: [item.url])
    }

    @objc func share(_ sender: Any?) {
        let urls = selectedURLs
        guard !urls.isEmpty else { return }
        let picker = NSSharingServicePicker(items: urls)
        if let button = sender as? NSButton, button.window != nil {
            picker.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        } else {
            let table = fileList.tableView
            let row = max(0, table.selectedRow)
            picker.show(relativeTo: table.rect(ofRow: row), of: table, preferredEdge: .minY)
        }
    }

    @objc func showProperties(_ sender: Any?) {
        PropertiesWindowController.show(for: selectedOrCurrent)
    }

    @objc func pinToQuickAccess(_ sender: Any?) {
        let folders = fileList.selectedItems.filter(\.isFolder).map(\.url)
        for url in folders.isEmpty ? [currentURL] : folders { Settings.shared.pin(url) }
    }

    @objc func unpinFromQuickAccess(_ sender: Any?) {
        let folders = fileList.selectedItems.filter(\.isFolder).map(\.url)
        for url in folders.isEmpty ? [currentURL] : folders { Settings.shared.unpin(url) }
    }

    // MARK: - Selection

    @objc func selectNone(_ sender: Any?) {
        fileList.tableView.deselectAll(nil)
    }

    @objc func invertSelection(_ sender: Any?) {
        let table = fileList.tableView
        let all = IndexSet(integersIn: 0..<table.numberOfRows)
        table.selectRowIndexes(all.subtracting(table.selectedRowIndexes), byExtendingSelection: false)
    }

    // MARK: - View options

    @objc func toggleHiddenFiles(_ sender: Any?) { Settings.shared.showHidden.toggle() }
    @objc func toggleExtensions(_ sender: Any?) { Settings.shared.showExtensions.toggle() }
    @objc func toggleNavigationPane(_ sender: Any?) { Settings.shared.showNavigationPane.toggle() }
    @objc func togglePreviewPane(_ sender: Any?) { Settings.shared.showPreviewPane.toggle() }

    @objc func sortByColumn(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let column = SortColumn(rawValue: raw) else { return }
        var order = Settings.shared.sortOrder
        if order.column == column {
            order.ascending.toggle()
        } else {
            order.column = column
            // Newest / largest first is the useful default for these.
            order.ascending = !(column == .dateModified || column == .dateCreated || column == .size)
        }
        Settings.shared.sortOrder = order
    }

    @objc func sortAscending(_ sender: Any?) {
        var order = Settings.shared.sortOrder
        order.ascending = true
        Settings.shared.sortOrder = order
    }

    @objc func sortDescending(_ sender: Any?) {
        var order = Settings.shared.sortOrder
        order.ascending = false
        Settings.shared.sortOrder = order
    }

    @objc func toggleFoldersFirst(_ sender: Any?) {
        var order = Settings.shared.sortOrder
        order.foldersFirst.toggle()
        Settings.shared.sortOrder = order
    }

    // MARK: - Validation

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let selected = fileList.selectedItems
        let editingText = view.window?.firstResponder is NSText
        let settings = Settings.shared
        switch item.action {
        case #selector(cut(_:)), #selector(copy(_:)), #selector(duplicate(_:)), #selector(share(_:)),
             #selector(compress(_:)), #selector(openSelection(_:)), #selector(quickLook(_:)):
            return !selected.isEmpty
        case #selector(paste(_:)), #selector(pasteIntoFolder(_:)):
            return FileClipboard.shared.hasFiles
        case #selector(moveToTrash(_:)), #selector(deletePermanently(_:)):
            return !editingText && !selected.isEmpty
        case #selector(renameSelection(_:)):
            return !editingText && selected.count == 1
        case #selector(newFolder(_:)), #selector(newTextDocument(_:)):
            return !isSearching
        case #selector(extract(_:)):
            return selected.count == 1 && selected[0].name.lowercased().hasSuffix(".zip")
        case #selector(showPackageContents(_:)):
            return selected.count == 1 && selected[0].isPackage
        case #selector(showInEnclosingFolder(_:)):
            return selected.count == 1
        case #selector(goBack(_:)):
            return canGoBack
        case #selector(goForward(_:)):
            return canGoForward
        case #selector(goUp(_:)):
            return !editingText && currentURL.path != "/"
        case #selector(toggleHiddenFiles(_:)):
            item.state = settings.showHidden ? .on : .off
        case #selector(toggleExtensions(_:)):
            item.state = settings.showExtensions ? .on : .off
        case #selector(toggleNavigationPane(_:)):
            item.state = settings.showNavigationPane ? .on : .off
        case #selector(togglePreviewPane(_:)):
            item.state = settings.showPreviewPane ? .on : .off
        case #selector(sortByColumn(_:)):
            item.state = (item.representedObject as? String) == settings.sortOrder.column.rawValue ? .on : .off
            if item.representedObject as? String == SortColumn.location.rawValue { return isSearching }
        case #selector(sortAscending(_:)):
            item.state = settings.sortOrder.ascending ? .on : .off
        case #selector(sortDescending(_:)):
            item.state = settings.sortOrder.ascending ? .off : .on
        case #selector(toggleFoldersFirst(_:)):
            item.state = settings.sortOrder.foldersFirst ? .on : .off
        default:
            break
        }
        return true
    }

    // MARK: - Context menu

    /// Right-click menu for the current selection, or for the folder background.
    func contextMenu() -> NSMenu {
        let menu = NSMenu()
        let selected = fileList.selectedItems

        func add(_ title: String, _ action: Selector, key: String = "", mods: NSEvent.ModifierFlags = [.command], object: Any? = nil, to target: NSMenu? = nil) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = mods
            item.target = self
            item.representedObject = object
            (target ?? menu).addItem(item)
        }

        if selected.isEmpty {
            let viewItem = NSMenuItem(title: "View", action: nil, keyEquivalent: "")
            viewItem.submenu = Menus.viewMenu(target: self)
            menu.addItem(viewItem)
            let sortItem = NSMenuItem(title: "Sort by", action: nil, keyEquivalent: "")
            sortItem.submenu = Menus.sortMenu(target: self)
            menu.addItem(sortItem)
            add("Refresh", #selector(refresh(_:)), key: "r")
            menu.addItem(.separator())
            add("Paste", #selector(paste(_:)), key: "v")
            if let undo = view.window?.undoManager, undo.canUndo {
                let item = NSMenuItem(title: undo.undoMenuItemTitle, action: Selector(("undo:")), keyEquivalent: "z")
                menu.addItem(item)
            }
            menu.addItem(.separator())
            let newItem = NSMenuItem(title: "New", action: nil, keyEquivalent: "")
            newItem.submenu = Menus.newMenu(target: self)
            menu.addItem(newItem)
            menu.addItem(.separator())
            add("Open in Terminal", #selector(openInTerminal(_:)))
            add("Show in Finder", #selector(showInFinder(_:)))
            add("Copy Path", #selector(copyPath(_:)), key: "c", mods: [.command, .option])
            if Settings.shared.isPinned(currentURL) {
                add("Unpin from Quick access", #selector(unpinFromQuickAccess(_:)))
            } else {
                add("Pin to Quick access", #selector(pinToQuickAccess(_:)))
            }
            menu.addItem(.separator())
            add("Properties", #selector(showProperties(_:)), key: "i")
            return menu
        }

        let single = selected.count == 1 ? selected[0] : nil
        let open = NSMenuItem(title: "Open", action: #selector(openSelection(_:)), keyEquivalent: "")
        open.target = self
        open.attributedTitle = NSAttributedString(string: "Open", attributes: [.font: NSFont.boldSystemFont(ofSize: 13)])
        menu.addItem(open)
        if selected.contains(where: \.isFolder) {
            add("Open in New Tab", #selector(openInNewTab(_:)))
            add("Open in New Window", #selector(openInNewWindow(_:)))
        }
        if !selected.contains(where: \.isFolder) {
            let openWith = NSMenuItem(title: "Open With", action: nil, keyEquivalent: "")
            openWith.submenu = Menus.openWithMenu(for: selected.map(\.url), target: self)
            menu.addItem(openWith)
        }
        if let single, single.isPackage {
            add("Show Package Contents", #selector(showPackageContents(_:)))
        }
        if isSearching {
            add("Open File Location", #selector(showInEnclosingFolder(_:)))
        }
        add("Quick Look", #selector(quickLook(_:)), key: " ", mods: [])
        menu.addItem(.separator())

        add("Cut", #selector(cut(_:)), key: "x")
        add("Copy", #selector(copy(_:)), key: "c")
        if let single, single.isFolder {
            add("Paste into “\(single.name)”", #selector(pasteIntoFolder(_:)), object: single.url)
        } else {
            add("Paste", #selector(paste(_:)), key: "v")
        }
        add("Copy Path", #selector(copyPath(_:)), key: "c", mods: [.command, .option])
        menu.addItem(.separator())

        if single != nil {
            let renameItem = NSMenuItem(title: "Rename", action: #selector(renameSelection(_:)), keyEquivalent: String(Character(UnicodeScalar(NSF2FunctionKey)!)))
            renameItem.keyEquivalentModifierMask = []
            renameItem.target = self
            menu.addItem(renameItem)
        }
        add("Duplicate", #selector(duplicate(_:)), key: "d")
        add("Move to Trash", #selector(moveToTrash(_:)), key: "\u{8}")
        add("Delete Permanently…", #selector(deletePermanently(_:)), key: "\u{8}", mods: [.command, .option])
        menu.addItem(.separator())

        add("Compress to ZIP File", #selector(compress(_:)))
        if let single, single.name.lowercased().hasSuffix(".zip") {
            add("Extract All", #selector(extract(_:)))
        }
        if selected.contains(where: \.isFolder) {
            let allPinned = selected.filter(\.isFolder).allSatisfy { Settings.shared.isPinned($0.url) }
            if allPinned {
                add("Unpin from Quick access", #selector(unpinFromQuickAccess(_:)))
            } else {
                add("Pin to Quick access", #selector(pinToQuickAccess(_:)))
            }
        }
        add("Share…", #selector(share(_:)))
        menu.addItem(.separator())
        add("Show in Finder", #selector(showInFinder(_:)))
        add("Open in Terminal", #selector(openInTerminal(_:)))
        menu.addItem(.separator())
        add("Properties", #selector(showProperties(_:)), key: "i")
        return menu
    }
}

/// Menus shared by the command bar, context menus and the menu bar.
enum Menus {
    private static func item(_ title: String, _ action: Selector, _ target: AnyObject?, key: String = "",
                             mods: NSEvent.ModifierFlags = [.command], object: Any? = nil, symbol: String? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = mods
        item.target = target
        item.representedObject = object
        if let symbol { item.image = NSImage.symbol(symbol, size: 13) }
        return item
    }

    static func newMenu(target: AnyObject?) -> NSMenu {
        let menu = NSMenu()
        menu.addItem(item("Folder", #selector(BrowserViewController.newFolder(_:)), target, key: "n", mods: [.command, .shift], symbol: "folder.badge.plus"))
        menu.addItem(item("Text Document", #selector(BrowserViewController.newTextDocument(_:)), target, key: "n", mods: [.command, .option], symbol: "doc.badge.plus"))
        return menu
    }

    static func sortMenu(target: AnyObject?) -> NSMenu {
        let menu = NSMenu()
        for column in [SortColumn.name, .dateModified, .dateCreated, .kind, .size, .location] {
            menu.addItem(item(column.title, #selector(BrowserViewController.sortByColumn(_:)), target, object: column.rawValue))
        }
        menu.addItem(.separator())
        menu.addItem(item("Ascending", #selector(BrowserViewController.sortAscending(_:)), target))
        menu.addItem(item("Descending", #selector(BrowserViewController.sortDescending(_:)), target))
        menu.addItem(.separator())
        menu.addItem(item("Folders First", #selector(BrowserViewController.toggleFoldersFirst(_:)), target))
        return menu
    }

    static func viewMenu(target: AnyObject?) -> NSMenu {
        let menu = NSMenu()
        menu.addItem(item("Navigation Pane", #selector(BrowserViewController.toggleNavigationPane(_:)), target, key: "s", mods: [.command, .option], symbol: "sidebar.left"))
        menu.addItem(item("Preview Pane", #selector(BrowserViewController.togglePreviewPane(_:)), target, key: "p", mods: [.command, .option], symbol: "sidebar.right"))
        menu.addItem(.separator())
        menu.addItem(item("Hidden Items", #selector(BrowserViewController.toggleHiddenFiles(_:)), target, key: ".", mods: [.command, .shift], symbol: "eye"))
        menu.addItem(item("File Name Extensions", #selector(BrowserViewController.toggleExtensions(_:)), target, symbol: "textformat"))
        return menu
    }

    static func moreMenu(target: AnyObject?) -> NSMenu {
        let menu = NSMenu()
        menu.addItem(item("Select All", #selector(NSResponder.selectAll(_:)), nil, key: "a"))
        menu.addItem(item("Select None", #selector(BrowserViewController.selectNone(_:)), target, key: "a", mods: [.command, .option]))
        menu.addItem(item("Invert Selection", #selector(BrowserViewController.invertSelection(_:)), target))
        menu.addItem(.separator())
        menu.addItem(item("Duplicate", #selector(BrowserViewController.duplicate(_:)), target, key: "d"))
        menu.addItem(item("Copy Path", #selector(BrowserViewController.copyPath(_:)), target, key: "c", mods: [.command, .option], symbol: "link"))
        menu.addItem(item("Compress to ZIP File", #selector(BrowserViewController.compress(_:)), target, symbol: "doc.zipper"))
        menu.addItem(item("Delete Permanently…", #selector(BrowserViewController.deletePermanently(_:)), target, key: "\u{8}", mods: [.command, .option]))
        menu.addItem(.separator())
        menu.addItem(item("Pin to Quick access", #selector(BrowserViewController.pinToQuickAccess(_:)), target, symbol: "pin"))
        menu.addItem(item("Open in Terminal", #selector(BrowserViewController.openInTerminal(_:)), target, symbol: "terminal"))
        menu.addItem(item("Show in Finder", #selector(BrowserViewController.showInFinder(_:)), target, symbol: "macwindow"))
        menu.addItem(.separator())
        menu.addItem(item("Properties", #selector(BrowserViewController.showProperties(_:)), target, key: "i", symbol: "info.circle"))
        return menu
    }

    /// Apps that can open the first selected file, default app first.
    static func openWithMenu(for urls: [URL], target: AnyObject?) -> NSMenu {
        let menu = NSMenu()
        guard let first = urls.first else { return menu }
        let ws = NSWorkspace.shared
        let defaultApp = ws.urlForApplication(toOpen: first)
        var apps = ws.urlsForApplications(toOpen: first)
        if let defaultApp { apps.removeAll { $0.path == defaultApp.path } }
        var seen = Set<String>()
        apps = apps.filter { seen.insert($0.lastPathComponent).inserted }
        apps.sort { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }

        func appItem(_ app: URL, suffix: String = "") -> NSMenuItem {
            let name = FileManager.default.displayName(atPath: app.path)
            let it = item(name + suffix, #selector(BrowserViewController.openWithApp(_:)), target, object: app)
            it.image = IconProvider.shared.icon(forPath: app.path, size: 16)
            return it
        }
        if let defaultApp {
            menu.addItem(appItem(defaultApp, suffix: " (default)"))
            menu.addItem(.separator())
        }
        for app in apps.prefix(40) { menu.addItem(appItem(app)) }
        if !apps.isEmpty { menu.addItem(.separator()) }
        menu.addItem(item("Other…", #selector(BrowserViewController.openWithOther(_:)), target))
        return menu
    }
}
