import AppKit
import CabinetCore
import UniformTypeIdentifiers

/// File icons without stalls.
///
/// Most files share an icon with every other file of the same type, so those come from a
/// per-type cache. Only items that can have their own icon (apps and other packages,
/// aliases, special folders) are looked up individually — on a background queue, with
/// the type icon shown until the real one arrives.
final class IconProvider {
    static let shared = IconProvider()

    private let typeCache = NSCache<NSString, NSImage>()
    private let fileCache = NSCache<NSString, NSImage>()
    private var inFlight: [String: [(NSImage) -> Void]] = [:]
    private let queue = DispatchQueue(label: "cabinet.icons", qos: .userInitiated, attributes: .concurrent)

    private lazy var specialFolders: Set<String> = {
        var set: Set<String> = ["/", "/Applications", "/System", "/Library", "/Users", NSHomeDirectory()]
        for url in Settings.defaultPinned { set.insert(url.path) }
        let fm = FileManager.default
        for d: FileManager.SearchPathDirectory in [.libraryDirectory, .sharedPublicDirectory, .developerDirectory] {
            if let url = fm.urls(for: d, in: .userDomainMask).first { set.insert(url.path) }
        }
        return set
    }()

    private init() {
        fileCache.countLimit = 2000
    }

    /// Returns an icon right away. If a better per-file icon is being loaded, `update`
    /// is called on the main thread when it's ready.
    func icon(for item: FileItem, size: CGFloat = 16, update: ((NSImage) -> Void)? = nil) -> NSImage {
        let needsOwnIcon = item.isPackage || item.isAlias || (item.isDirectory && specialFolders.contains(item.path))
        if needsOwnIcon {
            let key = item.path as NSString
            if let cached = fileCache.object(forKey: key) { return cached }
            loadFileIcon(path: item.path, size: size, update: update)
        }
        return typeIcon(for: item, size: size)
    }

    func typeIcon(for item: FileItem, size: CGFloat = 16) -> NSImage {
        let type: UTType
        if item.isFolder {
            type = .folder
        } else {
            type = item.contentType ?? .data
        }
        let key = "\(type.identifier)@\(Int(size))" as NSString
        if let cached = typeCache.object(forKey: key) { return cached }
        let image = (NSWorkspace.shared.icon(for: type).copy() as? NSImage) ?? NSImage()
        image.size = NSSize(width: size, height: size)
        typeCache.setObject(image, forKey: key)
        return image
    }

    /// Synchronous per-path icon, for the few places that need just one (sidebar, properties).
    func icon(forPath path: String, size: CGFloat) -> NSImage {
        let image = (NSWorkspace.shared.icon(forFile: path).copy() as? NSImage) ?? NSImage()
        image.size = NSSize(width: size, height: size)
        return image
    }

    private func loadFileIcon(path: String, size: CGFloat, update: ((NSImage) -> Void)?) {
        if inFlight[path] != nil {
            if let update { inFlight[path]?.append(update) }
            return
        }
        inFlight[path] = update.map { [$0] } ?? []
        queue.async { [weak self] in
            let image = (NSWorkspace.shared.icon(forFile: path).copy() as? NSImage) ?? NSImage()
            image.size = NSSize(width: size, height: size)
            DispatchQueue.main.async {
                guard let self else { return }
                self.fileCache.setObject(image, forKey: path as NSString)
                let callbacks = self.inFlight.removeValue(forKey: path) ?? []
                callbacks.forEach { $0(image) }
            }
        }
    }
}

extension NSImage {
    /// SF Symbol helper.
    static func symbol(_ name: String, size: CGFloat = 14, weight: NSFont.Weight = .regular) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config)
    }
}
