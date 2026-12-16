import AppKit
import CabinetCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    static var shared: AppDelegate { NSApp.delegate as! AppDelegate }

    private var controllers: [BrowserWindowController] = []

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.build()
        NSWindow.allowsAutomaticWindowTabbing = true
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Folders passed on the command line: `Cabinet.app/Contents/MacOS/Cabinet ~/Projects`
        // or `open -a Cabinet --args ~/Projects`.
        for arg in CommandLine.arguments.dropFirst() where !arg.hasPrefix("-") {
            let path = (arg as NSString).expandingTildeInPath
            if path.hasPrefix("/") { openLocation(URL(fileURLWithPath: path)) }
        }
        if controllers.isEmpty {
            openWindow(at: FileManager.default.homeDirectoryForCurrentUser)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { openWindow(at: FileManager.default.homeDirectoryForCurrentUser) }
        return true
    }

    /// Folders dropped on the Dock icon or opened with "Open With → Cabinet".
    func application(_ sender: NSApplication, open urls: [URL]) {
        for url in urls { openLocation(url) }
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    // MARK: - Windows & tabs

    var activeBrowser: BrowserViewController? {
        let window = NSApp.keyWindow ?? NSApp.mainWindow
        return (window?.windowController as? BrowserWindowController)?.browser
    }

    @discardableResult
    func openWindow(at url: URL) -> BrowserWindowController {
        let controller = BrowserWindowController(url: url)
        if let current = NSApp.keyWindow ?? controllers.last?.window, let window = controller.window {
            let topLeft = NSPoint(x: current.frame.minX, y: current.frame.maxY)
            window.setFrameTopLeftPoint(window.cascadeTopLeft(from: topLeft))
        }
        controllers.append(controller)
        controller.showWindow(nil)
        return controller
    }

    func openTab(at url: URL, in window: NSWindow) {
        let controller = BrowserWindowController(url: url)
        controllers.append(controller)
        guard let newWindow = controller.window else { return }
        window.addTabbedWindow(newWindow, ordered: .above)
        newWindow.makeKeyAndOrderFront(nil)
    }

    func windowClosed(_ controller: BrowserWindowController) {
        controllers.removeAll { $0 === controller }
    }

    private func openLocation(_ url: URL) {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return }
        let isPackage = (try? url.resourceValues(forKeys: [.isPackageKey]).isPackage) ?? false
        if isDir.boolValue && !isPackage {
            openWindow(at: url)
        } else {
            let controller = openWindow(at: url.deletingLastPathComponent())
            controller.browser.navigate(to: url.deletingLastPathComponent(), recordHistory: false, selecting: [url])
        }
    }

    @objc func newWindow(_ sender: Any?) {
        openWindow(at: activeBrowser?.currentURL ?? FileManager.default.homeDirectoryForCurrentUser)
    }

    @objc func showShortcuts(_ sender: Any?) {
        let alert = NSAlert()
        alert.messageText = "Keyboard Shortcuts"
        alert.informativeText = """
        Return — Open        F2 — Rename        Space — Quick Look
        ⌘X / ⌘C / ⌘V — Cut / Copy / Paste      Esc — Cancel cut
        Delete or ⌘⌫ — Move to Trash      ⇧Delete or ⌥⌘⌫ — Delete permanently
        ⌘Z / ⇧⌘Z — Undo / Redo        ⌘D — Duplicate
        Backspace or ⌘[ — Back        ⌘] — Forward
        ⌘↑ or ⌥↑ — Up one folder        ⌘↓ — Open
        ⌘L — Edit address        ⌘F — Search        ⌘R — Refresh
        ⇧⌘N — New folder        ⌥⌘N — New text document
        ⌘T — New tab        ⌘N — New window        ⌘W — Close tab
        ⇧⌘. — Show hidden items        ⌥⌘P — Preview pane
        ⌘I — Properties        ⌥⌘C — Copy path
        Mouse back / forward buttons and three-finger swipes navigate history.
        """
        alert.runModal()
    }
}

final class BrowserWindowController: NSWindowController, NSWindowDelegate {
    let browser: BrowserViewController

    init(url: URL) {
        browser = BrowserViewController(url: url)
        let window = BrowserWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1120, height: 700),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false
        )
        window.tabbingMode = .automatic
        window.tabbingIdentifier = "CabinetBrowser"
        window.minSize = NSSize(width: 680, height: 420)
        window.isRestorable = false
        window.contentViewController = browser
        window.setContentSize(NSSize(width: 1120, height: 700))
        super.init(window: window)
        window.delegate = self
        window.center()
        windowFrameAutosaveName = "CabinetBrowser"
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The "+" button in the tab bar and ⌘T.
    override func newWindowForTab(_ sender: Any?) {
        guard let window else { return }
        AppDelegate.shared.openTab(at: browser.currentURL, in: window)
    }

    func windowWillClose(_ notification: Notification) {
        AppDelegate.shared.windowClosed(self)
    }
}

/// Routes the mouse's back/forward side buttons to history navigation.
final class BrowserWindow: NSWindow {
    override func sendEvent(_ event: NSEvent) {
        if event.type == .otherMouseDown, let browser = (windowController as? BrowserWindowController)?.browser {
            switch event.buttonNumber {
            case 3: browser.goBack(nil); return
            case 4: browser.goForward(nil); return
            default: break
            }
        }
        super.sendEvent(event)
    }
}
