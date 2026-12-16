import AppKit

/// Cut / Copy / Paste for files, Windows-style.
///
/// Files are always put on the system pasteboard as file URLs, so a Copy here can be
/// pasted in Finder (and vice versa). A Cut additionally remembers which items are
/// "cut" so they're dimmed and get *moved* on paste. The cut is forgotten as soon as
/// anything else is copied, in any app.
final class FileClipboard {
    static let shared = FileClipboard()
    static let didChange = Notification.Name("CabinetClipboardDidChange")

    /// The general pasteboard, or a private one named by CABINET_PASTEBOARD (handy for
    /// testing a dev build without touching the clipboard you are using).
    private let pasteboard: NSPasteboard = {
        if let name = ProcessInfo.processInfo.environment["CABINET_PASTEBOARD"], !name.isEmpty {
            return NSPasteboard(name: NSPasteboard.Name(name))
        }
        return .general
    }()
    private var cutPaths: Set<String> = []
    private var cutChangeCount = -1

    private init() {}

    var isCut: Bool {
        !cutPaths.isEmpty && pasteboard.changeCount == cutChangeCount
    }

    func isMarkedCut(_ path: String) -> Bool {
        isCut && cutPaths.contains(path)
    }

    var hasFiles: Bool {
        pasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
    }

    func fileURLs() -> [URL] {
        (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    func copy(_ urls: [URL]) {
        write(urls)
        cutPaths = []
        notify()
    }

    func cut(_ urls: [URL]) {
        write(urls)
        cutPaths = Set(urls.map(\.path))
        cutChangeCount = pasteboard.changeCount
        notify()
    }

    /// After a cut has been pasted the clipboard is emptied, like Windows.
    func finishCut() {
        guard isCut else { return }
        pasteboard.clearContents()
        cutPaths = []
        notify()
    }

    /// Esc in the file list cancels a pending cut.
    func cancelCut() {
        guard isCut else { return }
        cutPaths = []
        notify()
    }

    func copyPaths(_ urls: [URL]) {
        pasteboard.clearContents()
        pasteboard.setString(urls.map(\.path).joined(separator: "\n"), forType: .string)
        cutPaths = []
        notify()
    }

    private func write(_ urls: [URL]) {
        pasteboard.clearContents()
        pasteboard.writeObjects(urls.map { $0 as NSURL })
    }

    private func notify() {
        NotificationCenter.default.post(name: FileClipboard.didChange, object: self)
    }
}
