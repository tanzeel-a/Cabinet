import AppKit
import CabinetCore
import Quartz

/// One browser tab: navigation bar, command bar, navigation pane, file list,
/// optional preview pane and status bar.
final class BrowserViewController: NSViewController, NSSplitViewDelegate, NSSearchFieldDelegate {
    private(set) var currentURL: URL
    private var backStack: [URL] = []
    private var forwardStack: [URL] = []

    private var allItems: [FileItem] = []
    private var loadError: Error?
    private var isLoading = false
    private var loadGeneration = 0
    private var pendingSelection: [URL]?
    private var watcher: FolderWatcher?
    private var reloadScheduled = false
    private var reloadPendingAfterRename = false
    private var freeSpaceText = ""
    private var busyMessage: String?

    // Search: typing filters this folder; Return searches all sub-folders.
    private var filterMatcher: NameMatcher?
    private var deepSearch: FileSearch?
    private var deepSearchQuery: String?
    private var searchResults: [FileItem]?
    private var searchFinished = true
    private var searchHitLimit = false

    let operations = OperationsCoordinator()
    let sidebar = SidebarController()
    let fileList = FileListController()

    let addressBar = AddressBar()
    let searchField = NSSearchField()
    private var backButton: HoverButton!
    private var forwardButton: HoverButton!
    private var upButton: HoverButton!
    private var commandButtons: [Selector: HoverButton] = [:]
    private(set) var shareButton: HoverButton!
    private let statusBar = StatusBar()
    private let splitView = NSSplitView()
    private let listContainer = NSView()
    private let emptyState = EmptyStateView()
    private let previewContainer = NSView()
    private var previewView: QLPreviewView?
    private let previewPlaceholder = NSTextField(wrappingLabelWithString: "Select a file to preview it.")
    private var previewWork: DispatchWorkItem?
    private var didInitialLayout = false

    init(url: URL) {
        currentURL = url.standardizedFileURL
        super.init(nibName: nil, bundle: nil)
        operations.browser = self
        sidebar.browser = self
        fileList.browser = self
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        deepSearch?.cancel()
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - Layout

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 1100, height: 680))

        let navRow = makeNavigationRow()
        let commandRow = makeCommandBar()
        let topLine = HairlineView()
        let bottomLine = HairlineView()

        splitView.isVertical = true
        splitView.dividerStyle = .thin
        splitView.delegate = self
        splitView.translatesAutoresizingMaskIntoConstraints = false

        fileList.scrollView.translatesAutoresizingMaskIntoConstraints = false
        listContainer.addSubview(fileList.scrollView)
        listContainer.addSubview(emptyState)
        emptyState.isHidden = true
        NSLayoutConstraint.activate([
            fileList.scrollView.leadingAnchor.constraint(equalTo: listContainer.leadingAnchor),
            fileList.scrollView.trailingAnchor.constraint(equalTo: listContainer.trailingAnchor),
            fileList.scrollView.topAnchor.constraint(equalTo: listContainer.topAnchor),
            fileList.scrollView.bottomAnchor.constraint(equalTo: listContainer.bottomAnchor),
            emptyState.leadingAnchor.constraint(equalTo: listContainer.leadingAnchor),
            emptyState.trailingAnchor.constraint(equalTo: listContainer.trailingAnchor),
            emptyState.topAnchor.constraint(equalTo: listContainer.topAnchor, constant: 24),
            emptyState.bottomAnchor.constraint(equalTo: listContainer.bottomAnchor),
        ])

        previewPlaceholder.alignment = .center
        previewPlaceholder.textColor = .secondaryLabelColor
        previewPlaceholder.translatesAutoresizingMaskIntoConstraints = false
        previewContainer.addSubview(previewPlaceholder)
        NSLayoutConstraint.activate([
            previewPlaceholder.centerXAnchor.constraint(equalTo: previewContainer.centerXAnchor),
            previewPlaceholder.centerYAnchor.constraint(equalTo: previewContainer.centerYAnchor),
            previewPlaceholder.widthAnchor.constraint(lessThanOrEqualTo: previewContainer.widthAnchor, constant: -24),
        ])

        splitView.addArrangedSubview(sidebar.container)
        splitView.addArrangedSubview(listContainer)
        splitView.addArrangedSubview(previewContainer)
        splitView.setHoldingPriority(NSLayoutConstraint.Priority(260), forSubviewAt: 0)
        splitView.setHoldingPriority(NSLayoutConstraint.Priority(240), forSubviewAt: 1)
        splitView.setHoldingPriority(NSLayoutConstraint.Priority(255), forSubviewAt: 2)
        sidebar.container.isHidden = !Settings.shared.showNavigationPane
        previewContainer.isHidden = !Settings.shared.showPreviewPane

        for v in [navRow, commandRow, topLine, splitView, bottomLine, statusBar] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        NSLayoutConstraint.activate([
            navRow.topAnchor.constraint(equalTo: root.topAnchor, constant: 6),
            navRow.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 8),
            navRow.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            commandRow.topAnchor.constraint(equalTo: navRow.bottomAnchor, constant: 4),
            commandRow.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 8),
            commandRow.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -8),
            topLine.topAnchor.constraint(equalTo: commandRow.bottomAnchor, constant: 5),
            topLine.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            topLine.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            splitView.topAnchor.constraint(equalTo: topLine.bottomAnchor),
            splitView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            splitView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bottomLine.topAnchor.constraint(equalTo: splitView.bottomAnchor),
            bottomLine.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bottomLine.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            statusBar.topAnchor.constraint(equalTo: bottomLine.bottomAnchor),
            statusBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            statusBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            statusBar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            sidebar.container.widthAnchor.constraint(greaterThanOrEqualToConstant: 130),
            listContainer.widthAnchor.constraint(greaterThanOrEqualToConstant: 260),
            previewContainer.widthAnchor.constraint(greaterThanOrEqualToConstant: 180),
        ])
        view = root

        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(settingsChanged), name: Settings.didChange, object: nil)
        nc.addObserver(self, selector: #selector(clipboardChanged), name: FileClipboard.didChange, object: nil)
        nc.addObserver(self, selector: #selector(splitViewResized), name: NSSplitView.didResizeSubviewsNotification, object: splitView)
        nc.addObserver(self, selector: #selector(appBecameActive), name: NSApplication.didBecomeActiveNotification, object: nil)

        navigate(to: currentURL, recordHistory: false)
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        guard !didInitialLayout, view.bounds.width > 0 else { return }
        didInitialLayout = true
        applyPaneWidths()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        focusFileList()
    }

    private func applyPaneWidths() {
        if !sidebar.container.isHidden {
            splitView.setPosition(Settings.shared.sidebarWidth, ofDividerAt: 0)
        }
        if !previewContainer.isHidden {
            splitView.setPosition(splitView.bounds.width - Settings.shared.previewWidth, ofDividerAt: 1)
        }
    }

    private func makeNavigationRow() -> NSView {
        backButton = HoverButton(title: "", symbol: "arrow.left", target: self, action: #selector(goBack(_:)))
        backButton.toolTip = "Back (⌘[ or Backspace)"
        forwardButton = HoverButton(title: "", symbol: "arrow.right", target: self, action: #selector(goForward(_:)))
        forwardButton.toolTip = "Forward (⌘])"
        upButton = HoverButton(title: "", symbol: "arrow.up", target: self, action: #selector(goUp(_:)))
        upButton.toolTip = "Up to parent folder (⌘↑)"
        let refresh = HoverButton(title: "", symbol: "arrow.clockwise", target: self, action: #selector(refresh(_:)))
        refresh.toolTip = "Refresh (⌘R)"

        addressBar.onSubmitText = { [weak self] text in self?.openTypedPath(text) }
        addressBar.onSelectURL = { [weak self] url in self?.navigate(to: url); self?.focusFileList() }
        addressBar.onFinishEditing = { [weak self] in self?.focusFileList() }

        searchField.placeholderString = "Search"
        searchField.sendsWholeSearchString = false
        searchField.sendsSearchStringImmediately = false
        searchField.target = self
        searchField.action = #selector(searchChanged(_:))
        searchField.delegate = self
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.controlSize = .large

        let row = NSStackView(views: [backButton, forwardButton, upButton, refresh, addressBar, searchField])
        row.orientation = .horizontal
        row.spacing = 2
        row.setCustomSpacing(8, after: refresh)
        row.setCustomSpacing(8, after: addressBar)
        addressBar.setContentHuggingPriority(.init(1), for: .horizontal)
        NSLayoutConstraint.activate([
            searchField.widthAnchor.constraint(equalToConstant: 230),
            addressBar.widthAnchor.constraint(greaterThanOrEqualToConstant: 200),
        ])
        return row
    }

    private func makeCommandBar() -> NSView {
        func button(_ title: String, _ symbol: String, _ action: Selector, _ tip: String) -> HoverButton {
            let b = HoverButton(title: title, symbol: symbol, target: self, action: action)
            b.toolTip = tip
            commandButtons[action] = b
            return b
        }

        let newButton = HoverButton(title: "New", symbol: "plus.circle", target: nil, action: nil)
        newButton.toolTip = "Create a new folder or file"
        newButton.dropDownMenu = Menus.newMenu(target: self)

        let cut = button("", "scissors", #selector(cut(_:)), "Cut (⌘X)")
        let copy = button("", "doc.on.doc", #selector(copy(_:)), "Copy (⌘C)")
        let paste = button("", "doc.on.clipboard", #selector(paste(_:)), "Paste (⌘V)")
        let rename = button("", "character.cursor.ibeam", #selector(renameSelection(_:)), "Rename (F2)")
        shareButton = button("", "square.and.arrow.up", #selector(share(_:)), "Share")
        let trash = button("", "trash", #selector(moveToTrash(_:)), "Move to Trash (Delete or ⌘⌫)")

        let sort = HoverButton(title: "Sort", symbol: "arrow.up.arrow.down", target: nil, action: nil)
        sort.dropDownMenu = Menus.sortMenu(target: self)
        let viewButton = HoverButton(title: "View", symbol: "list.bullet.rectangle", target: nil, action: nil)
        viewButton.dropDownMenu = Menus.viewMenu(target: self)
        let more = HoverButton(title: "", symbol: "ellipsis", target: nil, action: nil)
        more.toolTip = "See more"
        more.dropDownMenu = Menus.moreMenu(target: self)

        let row = NSStackView(views: [newButton, BarSeparator(), cut, copy, paste, rename, shareButton, trash,
                                      BarSeparator(), sort, viewButton, BarSeparator(), more])
        row.orientation = .horizontal
        row.spacing = 4
        row.setCustomSpacing(8, after: newButton)
        return row
    }

    // MARK: - Navigation

    func navigate(to url: URL, recordHistory: Bool = true, selecting: [URL] = []) {
        let target = url.standardizedFileURL
        if recordHistory && target.path != currentURL.path {
            backStack.append(currentURL)
            if backStack.count > 200 { backStack.removeFirst() }
            forwardStack.removeAll()
        }
        currentURL = target
        cancelSearch(clearField: true, refresh: false)
        addressBar.setURL(target)
        sidebar.highlight(target)
        searchField.placeholderString = "Search \(PlaceNames.displayName(target))"
        updateWindowTitle()
        updateNavigationButtons()
        load(selecting: selecting, isNavigation: true)
        updateFreeSpace()
    }

    private func updateWindowTitle() {
        guard let window = view.window else { return }
        window.title = PlaceNames.displayName(currentURL)
        window.representedURL = currentURL
        window.tab.toolTip = currentURL.path
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        updateWindowTitle()
    }

    private func updateNavigationButtons() {
        backButton?.isEnabled = !backStack.isEmpty
        forwardButton?.isEnabled = !forwardStack.isEmpty
        upButton?.isEnabled = currentURL.path != "/"
    }

    @objc func goBack(_ sender: Any?) {
        guard let previous = backStack.popLast() else { return }
        forwardStack.append(currentURL)
        let from = currentURL
        navigate(to: previous, recordHistory: false, selecting: [from])
    }

    @objc func goForward(_ sender: Any?) {
        guard let next = forwardStack.popLast() else { return }
        backStack.append(currentURL)
        navigate(to: next, recordHistory: false)
    }

    @objc func goUp(_ sender: Any?) {
        guard currentURL.path != "/" else { return }
        let from = currentURL
        navigate(to: currentURL.deletingLastPathComponent(), selecting: [from])
    }

    @objc func refresh(_ sender: Any?) {
        if searchResults != nil {
            startDeepSearch()
        } else {
            load()
        }
        updateFreeSpace()
    }

    @objc func goToLocation(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { navigate(to: url); focusFileList() }
    }

    @objc func editAddress(_ sender: Any?) {
        addressBar.beginEditing()
    }

    @objc func focusSearch(_ sender: Any?) {
        view.window?.makeFirstResponder(searchField)
    }

    func focusFileList() {
        view.window?.makeFirstResponder(fileList.tableView)
    }

    override func swipe(with event: NSEvent) {
        if event.deltaX > 0 { goBack(nil) } else if event.deltaX < 0 { goForward(nil) }
    }

    /// Path typed into the address bar: folders are opened here, files with their app.
    private func openTypedPath(_ text: String) {
        var path = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return }
        if path.hasPrefix("file://"), let u = URL(string: path) { path = u.path }
        path = (path as NSString).expandingTildeInPath
        if !path.hasPrefix("/") { path = currentURL.appendingPathComponent(path).path }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            let alert = NSAlert()
            alert.messageText = "Can't find “\(text)”."
            alert.informativeText = "Check the spelling and try again."
            alert.beginSheetModal(for: view.window!) { [weak self] _ in self?.addressBar.beginEditing() }
            return
        }
        let isPackage = (try? url.resourceValues(forKeys: [.isPackageKey]).isPackage) ?? false
        if isDir.boolValue && !isPackage {
            navigate(to: url)
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Loading

    private func load(selecting: [URL]? = nil, isNavigation: Bool = false, thenRename renameURL: URL? = nil) {
        // A newer load replaces an older one, so remember what the older one meant to select
        // (e.g. a just-renamed item) instead of letting a plain refresh drop it.
        if let selecting { pendingSelection = selecting }
        loadGeneration += 1
        let generation = loadGeneration
        let url = currentURL
        if isNavigation { watcher = nil }
        isLoading = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, self.loadGeneration == generation, self.isLoading else { return }
            self.statusBar.isBusy = true
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try DirectoryLoader.load(url) }
            DispatchQueue.main.async {
                guard let self, self.loadGeneration == generation else { return }
                self.isLoading = false
                self.statusBar.isBusy = self.busyMessage != nil || !self.searchFinished
                switch result {
                case .success(let items):
                    self.allItems = items
                    self.loadError = nil
                case .failure(let error):
                    self.allItems = []
                    self.loadError = error
                }
                if self.watcher == nil { self.startWatching() }
                let wanted = self.pendingSelection
                self.pendingSelection = nil
                self.refreshDisplayedItems(selecting: wanted, scrollToTop: isNavigation)
                if let renameURL, let item = self.fileList.items.first(where: { $0.name == renameURL.lastPathComponent }) {
                    self.fileList.beginRename(item)
                }
            }
        }
    }

    private func startWatching() {
        watcher = FolderWatcher(url: currentURL) { [weak self] event in
            switch event {
            case .contentsChanged: self?.scheduleReload()
            case .folderGone: self?.currentFolderDisappeared()
            }
        }
    }

    private func scheduleReload() {
        guard !reloadScheduled else { return }
        reloadScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self else { return }
            self.reloadScheduled = false
            if self.fileList.isRenaming {
                self.reloadPendingAfterRename = true
                return
            }
            self.load()
        }
    }

    private func currentFolderDisappeared() {
        var url = currentURL
        while url.path != "/" && !FileManager.default.fileExists(atPath: url.path) {
            url = url.deletingLastPathComponent()
        }
        if url.path != currentURL.path {
            navigate(to: url, recordHistory: false)
        } else {
            watcher = nil
            load()
        }
    }

    /// Called after any operation that may have changed what's on screen.
    func operationFinished(selecting: [URL]?) {
        if searchResults != nil {
            searchResults = searchResults?.filter { itemExists(at: $0.url) }
            if let selecting {
                let have = Set(searchResults?.map(\.path) ?? [])
                for url in selecting where !have.contains(url.path) && url.deletingLastPathComponent().path.hasPrefix(currentURL.path) {
                    if let item = FileItem.load(url) { searchResults?.append(item) }
                }
            }
            refreshDisplayedItems(selecting: selecting)
            return
        }
        load(selecting: selecting)
    }

    func renameDidEnd() {
        if reloadPendingAfterRename {
            reloadPendingAfterRename = false
            load()
        }
    }

    @objc private func appBecameActive() {
        // Network shares don't always send file-system events; re-read them when coming back.
        let isLocal = (try? currentURL.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) ?? true
        if !isLocal && view.window?.isVisible == true && searchResults == nil && !fileList.isRenaming { load() }
    }

    private func refreshDisplayedItems(selecting: [URL]? = nil, scrollToTop: Bool = false) {
        var items: [FileItem]
        if let searchResults {
            items = searchResults
        } else {
            items = allItems
            if let matcher = filterMatcher, !matcher.isEmpty {
                items = items.filter { matcher.matches($0.name) }
            }
        }
        if !Settings.shared.showHidden {
            items = items.filter { !$0.isHidden }
        }
        items = FileSorter.sort(items, by: Settings.shared.sortOrder)
        fileList.setItems(items, selecting: selecting, scrollToTop: scrollToTop)
        updateEmptyState()
        updateStatus()
        updateCommandBar()
        updatePreview()
    }

    private func updateEmptyState() {
        if let error = loadError {
            let ns = error as NSError
            let denied = ns.domain == NSPOSIXErrorDomain && (ns.code == Int(EPERM) || ns.code == Int(EACCES))
            if denied {
                emptyState.show("You don't have permission to see the contents of “\(PlaceNames.displayName(currentURL))”.\n\nIf this is a protected location, give Cabinet Full Disk Access in System Settings.",
                                button: "Open Privacy Settings", target: self, action: #selector(openPrivacySettings))
            } else {
                emptyState.show("Couldn't open this folder.\n\n\(error.localizedDescription)")
            }
            return
        }
        guard fileList.items.isEmpty, !isLoading else { emptyState.isHidden = true; return }
        if searchResults != nil {
            emptyState.show(searchFinished ? "No items match your search." : "Searching…")
        } else if let matcher = filterMatcher, !matcher.isEmpty {
            emptyState.show("No items in this folder match “\(matcher.query)”.\nPress Return to search all sub-folders.")
        } else {
            emptyState.show("This folder is empty.")
        }
    }

    @objc private func openPrivacySettings() {
        SystemActions.openFullDiskAccessSettings()
    }

    private func updateFreeSpace() {
        let url = currentURL
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
            // "Important usage" includes purgeable space on APFS but reads 0 on HFS+/FAT drives.
            let important = values?.volumeAvailableCapacityForImportantUsage ?? 0
            let bytes = important > 0 ? important : values?.volumeAvailableCapacity.map(Int64.init)
            DispatchQueue.main.async {
                guard let self, self.currentURL == url else { return }
                self.freeSpaceText = bytes.map { "\(Formatters.size($0)) available" } ?? ""
                self.updateStatus()
            }
        }
    }

    func setBusy(_ busy: Bool, message: String? = nil) {
        busyMessage = busy ? (message ?? "Working…") : nil
        statusBar.isBusy = busy || !searchFinished
        updateStatus()
    }

    private func updateStatus() {
        let shown = fileList.items
        let selected = fileList.selectedItems
        var left: String
        if searchResults != nil {
            left = "\(Formatters.count(shown.count)) result\(shown.count == 1 ? "" : "s")"
            if !searchFinished { left += " — searching sub-folders…" }
            if searchHitLimit { left += " (showing the first \(Formatters.count(shown.count)))" }
        } else if let matcher = filterMatcher, !matcher.isEmpty {
            let total = Settings.shared.showHidden ? allItems.count : allItems.reduce(0) { $0 + ($1.isHidden ? 0 : 1) }
            left = "\(Formatters.count(shown.count)) of \(Formatters.items(total)) match — press Return to search sub-folders"
        } else {
            left = Formatters.items(shown.count)
        }
        if !selected.isEmpty {
            left += "    │    \(Formatters.count(selected.count)) selected"
            let files = selected.filter { !$0.isDirectory }
            if !files.isEmpty {
                left += "  \(Formatters.size(files.reduce(0) { $0 + max(0, $1.size) }))"
            }
        }
        statusBar.leftLabel.stringValue = left
        statusBar.rightLabel.stringValue = busyMessage ?? freeSpaceText
    }

    // MARK: - Search

    @objc private func searchChanged(_ sender: NSSearchField) {
        let query = sender.stringValue.trimmingCharacters(in: .whitespaces)
        if query.isEmpty {
            cancelSearch(clearField: false, refresh: true)
            return
        }
        // The field sends its typing action after a short pause, so it can arrive just after
        // Return started a sub-folder search for the same text; don't let it undo that search.
        if searchResults != nil && query == deepSearchQuery { return }
        deepSearch?.cancel()
        deepSearch = nil
        deepSearchQuery = nil
        searchResults = nil
        searchFinished = true
        fileList.setSearchMode(false)
        filterMatcher = NameMatcher(query)
        refreshDisplayedItems(selecting: [])
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard control === searchField else { return false }
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            startDeepSearch()
            return true
        case #selector(NSResponder.moveDown(_:)):
            focusFileList()
            if fileList.tableView.selectedRow < 0 && fileList.tableView.numberOfRows > 0 {
                fileList.tableView.selectRowIndexes([0], byExtendingSelection: false)
            }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            if searchField.stringValue.isEmpty {
                focusFileList()
                return true
            }
            return false
        default:
            return false
        }
    }

    private func startDeepSearch() {
        let query = searchField.stringValue.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return }
        deepSearch?.cancel()
        filterMatcher = nil
        searchResults = []
        searchFinished = false
        searchHitLimit = false
        fileList.setSearchMode(true, root: currentURL)
        statusBar.isBusy = true
        let search = FileSearch(root: currentURL, query: query, includeHidden: Settings.shared.showHidden)
        deepSearch = search
        deepSearchQuery = query
        refreshDisplayedItems(selecting: [], scrollToTop: true)
        search.start { [weak self] batch, finished, hitLimit in
            guard let self, self.deepSearch === search else { return }
            self.searchResults?.append(contentsOf: batch)
            if finished {
                self.searchFinished = true
                self.searchHitLimit = hitLimit
                self.statusBar.isBusy = self.busyMessage != nil
            }
            self.refreshDisplayedItems()
        }
    }

    private func cancelSearch(clearField: Bool, refresh: Bool) {
        deepSearch?.cancel()
        deepSearch = nil
        deepSearchQuery = nil
        let wasSearching = searchResults != nil || filterMatcher != nil
        searchResults = nil
        filterMatcher = nil
        searchFinished = true
        searchHitLimit = false
        fileList.setSearchMode(false)
        statusBar.isBusy = busyMessage != nil
        if clearField { searchField.stringValue = "" }
        if wasSearching && refresh { refreshDisplayedItems() }
    }

    // MARK: - Selection, preview, command bar

    func selectionDidChange() {
        updateStatus()
        updateCommandBar()
        updatePreview()
    }

    @objc private func clipboardChanged() {
        updateCommandBar()
    }

    private func updateCommandBar() {
        let hasSelection = !fileList.selectedItems.isEmpty
        for action in [#selector(cut(_:)), #selector(copy(_:)), #selector(share(_:)), #selector(moveToTrash(_:))] {
            commandButtons[action]?.isEnabled = hasSelection
        }
        commandButtons[#selector(renameSelection(_:))]?.isEnabled = fileList.selectedItems.count == 1
        commandButtons[#selector(paste(_:))]?.isEnabled = FileClipboard.shared.hasFiles
    }

    private func updatePreview() {
        guard !previewContainer.isHidden else { return }
        previewWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.showPreview() }
        previewWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)
    }

    private func showPreview() {
        let selected = fileList.selectedItems
        guard selected.count == 1, let item = selected.first, !item.isFolder else {
            previewView?.previewItem = nil
            previewView?.isHidden = true
            previewPlaceholder.stringValue = selected.count > 1 ? "\(selected.count) items selected." : "Select a file to preview it."
            previewPlaceholder.isHidden = false
            return
        }
        if previewView == nil {
            let pv = QLPreviewView(frame: previewContainer.bounds, style: .normal)!
            pv.autoresizingMask = [.width, .height]
            pv.shouldCloseWithWindow = false
            previewContainer.addSubview(pv)
            previewView = pv
        }
        previewPlaceholder.isHidden = true
        previewView?.isHidden = false
        previewView?.previewItem = item.url as NSURL
    }

    // MARK: - Settings & panes

    @objc private func settingsChanged() {
        fileList.applySortIndicator(Settings.shared.sortOrder)
        let showNav = Settings.shared.showNavigationPane
        let showPreview = Settings.shared.showPreviewPane
        let paneChanged = sidebar.container.isHidden == showNav || previewContainer.isHidden == showPreview
        sidebar.container.isHidden = !showNav
        previewContainer.isHidden = !showPreview
        if paneChanged {
            splitView.adjustSubviews()
            applyPaneWidths()
            if !showPreview { previewView?.previewItem = nil }
        }
        refreshDisplayedItems()
        fileList.reloadVisibleRows()
    }

    @objc private func splitViewResized() {
        guard didInitialLayout, view.window != nil, view.inLiveResize == false else { return }
        if !sidebar.container.isHidden && sidebar.container.frame.width > 100 {
            Settings.shared.sidebarWidth = sidebar.container.frame.width
        }
        if !previewContainer.isHidden && previewContainer.frame.width > 100 {
            Settings.shared.previewWidth = previewContainer.frame.width
        }
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        dividerIndex == 0 ? min(proposedMaximumPosition, 480) : proposedMaximumPosition
    }

    // MARK: - Helpers used by menus

    var dropTargetFolder: URL { currentURL }

    var canGoBack: Bool { !backStack.isEmpty }
    var canGoForward: Bool { !forwardStack.isEmpty }

    var selectedURLs: [URL] { fileList.selectedItems.map(\.url) }

    /// The selection, or the current folder when nothing is selected.
    var selectedOrCurrent: [URL] {
        let urls = selectedURLs
        return urls.isEmpty ? [currentURL] : urls
    }

    var isSearching: Bool { searchResults != nil }

    func rename(_ item: FileItem, to newName: String) {
        if let newURL = operations.rename(item.url, to: newName, isFolder: item.isFolder) {
            if searchResults != nil, let index = searchResults?.firstIndex(of: item), let updated = FileItem.load(newURL) {
                searchResults?[index] = updated
            }
            operationFinished(selecting: [newURL])
        }
    }

    func startRenaming(_ url: URL) {
        load(selecting: [url], thenRename: url)
    }

    /// Opens items the Windows way: folders navigate here, files open in their default app.
    func openItems(_ items: [FileItem]) {
        guard !items.isEmpty else { return }
        if items.count == 1, let item = items.first {
            if item.isFolder {
                navigate(to: item.url)
                return
            }
            if item.isAlias && !item.isSymlink, let target = try? URL(resolvingAliasFileAt: item.url) {
                var isDir: ObjCBool = false
                let isPackage = (try? target.resourceValues(forKeys: [.isPackageKey]).isPackage) ?? false
                if FileManager.default.fileExists(atPath: target.path, isDirectory: &isDir), isDir.boolValue, !isPackage {
                    navigate(to: target)
                    return
                }
            }
            NSWorkspace.shared.open(item.url)
            return
        }
        let folders = items.filter(\.isFolder)
        let files = items.filter { !$0.isFolder }
        if files.count > 15 {
            let alert = NSAlert()
            alert.messageText = "Open \(files.count) files?"
            alert.addButton(withTitle: "Open")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        if let window = view.window {
            for folder in folders { AppDelegate.shared.openTab(at: folder.url, in: window) }
        }
        for file in files { NSWorkspace.shared.open(file.url) }
    }
}
