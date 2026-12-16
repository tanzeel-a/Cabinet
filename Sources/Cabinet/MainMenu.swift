import AppKit
import CabinetCore

/// The menu bar. Most items target the first responder, which resolves to the
/// browser tab in the key window.
enum MainMenu {
    private typealias B = BrowserViewController

    private static func key(_ scalar: Int) -> String { String(Character(UnicodeScalar(scalar)!)) }

    private static func add(_ menu: NSMenu, _ title: String, _ action: Selector?, _ key: String = "",
                            _ mods: NSEvent.ModifierFlags = [.command], target: AnyObject? = nil, object: Any? = nil) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = mods
        item.target = target
        item.representedObject = object
        menu.addItem(item)
    }

    private static func submenu(_ title: String, in bar: NSMenu) -> NSMenu {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let menu = NSMenu(title: title)
        item.submenu = menu
        bar.addItem(item)
        return menu
    }

    static func build() -> NSMenu {
        let bar = NSMenu()
        let appName = "Cabinet"

        // App
        let app = submenu(appName, in: bar)
        add(app, "About \(appName)", #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
        app.addItem(.separator())
        let servicesItem = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        let services = NSMenu(title: "Services")
        servicesItem.submenu = services
        NSApp.servicesMenu = services
        app.addItem(servicesItem)
        app.addItem(.separator())
        add(app, "Hide \(appName)", #selector(NSApplication.hide(_:)), "h")
        add(app, "Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
        add(app, "Show All", #selector(NSApplication.unhideAllApplications(_:)))
        app.addItem(.separator())
        add(app, "Quit \(appName)", #selector(NSApplication.terminate(_:)), "q")

        // File
        let file = submenu("File", in: bar)
        add(file, "New Window", #selector(AppDelegate.newWindow(_:)), "n", target: AppDelegate.shared)
        add(file, "New Tab", #selector(NSResponder.newWindowForTab(_:)), "t")
        add(file, "New Folder", #selector(B.newFolder(_:)), "n", [.command, .shift])
        add(file, "New Text Document", #selector(B.newTextDocument(_:)), "n", [.command, .option])
        file.addItem(.separator())
        add(file, "Open", #selector(B.openSelection(_:)), "o")
        add(file, "Open in New Tab", #selector(B.openInNewTab(_:)), "o", [.command, .control])
        add(file, "Open in New Window", #selector(B.openInNewWindow(_:)), "o", [.command, .option])
        add(file, "Close", #selector(NSWindow.performClose(_:)), "w")
        file.addItem(.separator())
        add(file, "Properties", #selector(B.showProperties(_:)), "i")
        add(file, "Rename", #selector(B.renameSelection(_:)), key(NSF2FunctionKey), [])
        add(file, "Duplicate", #selector(B.duplicate(_:)), "d")
        add(file, "Compress to ZIP File", #selector(B.compress(_:)))
        add(file, "Extract All", #selector(B.extract(_:)))
        file.addItem(.separator())
        add(file, "Show in Finder", #selector(B.showInFinder(_:)), "r", [.command, .shift])
        add(file, "Open in Terminal", #selector(B.openInTerminal(_:)), "t", [.command, .option])
        add(file, "Pin to Quick access", #selector(B.pinToQuickAccess(_:)))
        file.addItem(.separator())
        add(file, "Move to Trash", #selector(B.moveToTrash(_:)), key(NSBackspaceCharacter))
        add(file, "Delete Permanently…", #selector(B.deletePermanently(_:)), key(NSBackspaceCharacter), [.command, .option])

        // Edit
        let edit = submenu("Edit", in: bar)
        add(edit, "Undo", Selector(("undo:")), "z")
        add(edit, "Redo", Selector(("redo:")), "z", [.command, .shift])
        edit.addItem(.separator())
        add(edit, "Cut", #selector(NSText.cut(_:)), "x")
        add(edit, "Copy", #selector(NSText.copy(_:)), "c")
        add(edit, "Paste", #selector(NSText.paste(_:)), "v")
        add(edit, "Copy Path", #selector(B.copyPath(_:)), "c", [.command, .option])
        edit.addItem(.separator())
        add(edit, "Select All", #selector(NSText.selectAll(_:)), "a")
        add(edit, "Select None", #selector(B.selectNone(_:)), "a", [.command, .option])
        add(edit, "Invert Selection", #selector(B.invertSelection(_:)))
        edit.addItem(.separator())
        add(edit, "Find", #selector(B.focusSearch(_:)), "f")

        // View
        let view = submenu("View", in: bar)
        add(view, "Navigation Pane", #selector(B.toggleNavigationPane(_:)), "s", [.command, .option])
        add(view, "Preview Pane", #selector(B.togglePreviewPane(_:)), "p", [.command, .option])
        view.addItem(.separator())
        add(view, "Hidden Items", #selector(B.toggleHiddenFiles(_:)), ".", [.command, .shift])
        add(view, "File Name Extensions", #selector(B.toggleExtensions(_:)))
        view.addItem(.separator())
        let sortItem = NSMenuItem(title: "Sort By", action: nil, keyEquivalent: "")
        sortItem.submenu = Menus.sortMenu(target: nil)
        view.addItem(sortItem)
        view.addItem(.separator())
        add(view, "Refresh", #selector(B.refresh(_:)), "r")
        view.addItem(.separator())

        // Go
        let go = submenu("Go", in: bar)
        add(go, "Back", #selector(B.goBack(_:)), "[")
        add(go, "Forward", #selector(B.goForward(_:)), "]")
        add(go, "Enclosing Folder", #selector(B.goUp(_:)), key(NSUpArrowFunctionKey))
        go.addItem(.separator())
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let places: [(String, URL, String, NSEvent.ModifierFlags)] = [
            ("Home", home, "h", [.command, .shift]),
            ("Desktop", home.appendingPathComponent("Desktop"), "d", [.command, .shift]),
            ("Documents", home.appendingPathComponent("Documents"), "o", [.command, .shift]),
            ("Downloads", home.appendingPathComponent("Downloads"), "l", [.command, .option]),
            ("Applications", URL(fileURLWithPath: "/Applications"), "a", [.command, .shift]),
            ("Utilities", URL(fileURLWithPath: "/Applications/Utilities"), "u", [.command, .shift]),
            ("iCloud Drive", home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs"), "i", [.command, .shift]),
            ("Computer", URL(fileURLWithPath: "/"), "c", [.command, .shift]),
        ]
        for (title, url, k, mods) in places where fm.fileExists(atPath: url.path) {
            add(go, title, #selector(B.goToLocation(_:)), k, mods, object: url)
        }
        go.addItem(.separator())
        add(go, "Go to Folder…", #selector(B.editAddress(_:)), "g", [.command, .shift])
        add(go, "Edit Address", #selector(B.editAddress(_:)), "l")

        // Window
        let window = submenu("Window", in: bar)
        add(window, "Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")
        add(window, "Zoom", #selector(NSWindow.performZoom(_:)))
        window.addItem(.separator())
        add(window, "Bring All to Front", #selector(NSApplication.arrangeInFront(_:)))
        NSApp.windowsMenu = window

        // Help
        let help = submenu("Help", in: bar)
        add(help, "Keyboard Shortcuts", #selector(AppDelegate.showShortcuts(_:)), "/", [.command], target: AppDelegate.shared)
        NSApp.helpMenu = help

        return bar
    }
}
