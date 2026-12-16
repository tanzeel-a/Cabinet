import Dispatch
import Foundation

/// Watches one folder for entries being added, removed or renamed, using a kqueue
/// vnode source (no polling, no recursive FSEvents stream).
public final class FolderWatcher {
    public enum Event {
        /// Something inside the folder changed.
        case contentsChanged
        /// The folder itself was deleted, renamed or moved.
        case folderGone
    }

    private var source: DispatchSourceFileSystemObject?

    public init?(url: URL, queue: DispatchQueue = .main, handler: @escaping (Event) -> Void) {
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .delete, .rename, .link, .revoke],
            queue: queue
        )
        src.setEventHandler { [weak src] in
            guard let src else { return }
            let flags = src.data
            if flags.contains(.delete) || flags.contains(.rename) || flags.contains(.revoke) {
                handler(.folderGone)
            } else {
                handler(.contentsChanged)
            }
        }
        src.setCancelHandler { close(fd) }
        src.resume()
        source = src
    }

    public func cancel() {
        source?.cancel()
        source = nil
    }

    deinit { cancel() }
}
