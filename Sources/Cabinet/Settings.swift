import AppKit
import CabinetCore

/// App-wide preferences, persisted in UserDefaults. Every change posts
/// `Settings.didChange` so all open windows update together.
final class Settings {
    static let shared = Settings()
    static let didChange = Notification.Name("CabinetSettingsDidChange")

    private let defaults = UserDefaults.standard

    private init() {
        defaults.register(defaults: [
            "showHidden": false,
            "showExtensions": true,
            "sortColumn": SortColumn.name.rawValue,
            "sortAscending": true,
            "foldersFirst": true,
            "showNavigationPane": true,
            "showPreviewPane": false,
            "sidebarWidth": 220.0,
            "previewWidth": 320.0,
        ])
    }

    private func changed() {
        NotificationCenter.default.post(name: Settings.didChange, object: self)
    }

    var showHidden: Bool {
        get { defaults.bool(forKey: "showHidden") }
        set { defaults.set(newValue, forKey: "showHidden"); changed() }
    }

    var showExtensions: Bool {
        get { defaults.bool(forKey: "showExtensions") }
        set { defaults.set(newValue, forKey: "showExtensions"); changed() }
    }

    var showNavigationPane: Bool {
        get { defaults.bool(forKey: "showNavigationPane") }
        set { defaults.set(newValue, forKey: "showNavigationPane"); changed() }
    }

    var showPreviewPane: Bool {
        get { defaults.bool(forKey: "showPreviewPane") }
        set { defaults.set(newValue, forKey: "showPreviewPane"); changed() }
    }

    var sidebarWidth: CGFloat {
        get { CGFloat(defaults.double(forKey: "sidebarWidth")) }
        set { defaults.set(Double(newValue), forKey: "sidebarWidth") }
    }

    var previewWidth: CGFloat {
        get { CGFloat(defaults.double(forKey: "previewWidth")) }
        set { defaults.set(Double(newValue), forKey: "previewWidth") }
    }

    var sortOrder: FileSortOrder {
        get {
            FileSortOrder(
                column: SortColumn(rawValue: defaults.string(forKey: "sortColumn") ?? "") ?? .name,
                ascending: defaults.bool(forKey: "sortAscending"),
                foldersFirst: defaults.bool(forKey: "foldersFirst")
            )
        }
        set {
            defaults.set(newValue.column.rawValue, forKey: "sortColumn")
            defaults.set(newValue.ascending, forKey: "sortAscending")
            defaults.set(newValue.foldersFirst, forKey: "foldersFirst")
            changed()
        }
    }

    /// Folders shown under "Quick access" in the navigation pane.
    var pinnedFolders: [URL] {
        get {
            if let paths = defaults.stringArray(forKey: "pinnedFolders") {
                return paths.map { URL(fileURLWithPath: $0, isDirectory: true) }
            }
            return Settings.defaultPinned
        }
        set {
            defaults.set(newValue.map(\.path), forKey: "pinnedFolders")
            changed()
        }
    }

    func isPinned(_ url: URL) -> Bool {
        pinnedFolders.contains { $0.path == url.path }
    }

    func pin(_ url: URL) {
        guard !isPinned(url) else { return }
        pinnedFolders = pinnedFolders + [url]
    }

    func unpin(_ url: URL) {
        pinnedFolders = pinnedFolders.filter { $0.path != url.path }
    }

    static var defaultPinned: [URL] {
        let fm = FileManager.default
        var list: [URL] = [fm.homeDirectoryForCurrentUser]
        let dirs: [FileManager.SearchPathDirectory] = [
            .desktopDirectory, .downloadsDirectory, .documentDirectory,
            .picturesDirectory, .musicDirectory, .moviesDirectory, .applicationDirectory,
        ]
        for d in dirs {
            if let url = fm.urls(for: d, in: d == .applicationDirectory ? .localDomainMask : .userDomainMask).first {
                list.append(url)
            }
        }
        let iCloud = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
        if fm.fileExists(atPath: iCloud.path) { list.append(iCloud) }
        return list
    }
}

/// Display names for well-known places ("Macintosh HD", "iCloud Drive", localized folder names).
enum PlaceNames {
    static func displayName(_ url: URL) -> String {
        let path = url.path
        if path == "/" {
            return (try? url.resourceValues(forKeys: [.volumeLocalizedNameKey]).volumeLocalizedName) ?? "Macintosh HD"
        }
        if path.hasSuffix("/Library/Mobile Documents/com~apple~CloudDocs") { return "iCloud Drive" }
        return FileManager.default.displayName(atPath: path)
    }
}
