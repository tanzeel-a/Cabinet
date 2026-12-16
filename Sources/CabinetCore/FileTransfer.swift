import Darwin
import Foundation

public enum TransferMode: Sendable {
    case copy, move
}

/// One top-level item of a copy or move: where it comes from and the exact path it should end up at.
public struct TransferItem: Sendable, Equatable {
    public let source: URL
    public let destination: URL
    /// When true, whatever is already at `destination` is moved to the Trash first.
    public let replaceExisting: Bool

    public init(source: URL, destination: URL, replaceExisting: Bool = false) {
        self.source = source
        self.destination = destination
        self.replaceExisting = replaceExisting
    }
}

/// Thread-safe progress counters, written by the worker and read by the UI.
public final class TransferProgress: @unchecked Sendable {
    public struct Snapshot: Sendable {
        public var totalBytes: Int64
        public var completedBytes: Int64
        public var totalItems: Int
        public var completedItems: Int
        public var currentName: String
        public var isPreparing: Bool
        public var isCancelled: Bool

        public var fraction: Double {
            if totalBytes > 0 { return min(1, Double(completedBytes) / Double(totalBytes)) }
            if totalItems > 0 { return min(1, Double(completedItems) / Double(totalItems)) }
            return 0
        }
    }

    private let lock = NSLock()
    private var s = Snapshot(totalBytes: 0, completedBytes: 0, totalItems: 0, completedItems: 0,
                             currentName: "", isPreparing: true, isCancelled: false)
    private var finishedBytes: Int64 = 0

    public init() {}

    public func snapshot() -> Snapshot {
        lock.lock(); defer { lock.unlock() }
        return s
    }

    public var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return s.isCancelled
    }

    public func cancel() {
        lock.lock(); s.isCancelled = true; lock.unlock()
    }

    func begin(totalBytes: Int64, totalItems: Int) {
        lock.lock()
        s.totalBytes = totalBytes
        s.totalItems = totalItems
        s.isPreparing = false
        lock.unlock()
    }

    func setCurrentName(_ name: String) {
        lock.lock(); s.currentName = name; lock.unlock()
    }

    func setCurrentFileBytes(_ bytes: Int64) {
        lock.lock(); s.completedBytes = finishedBytes + bytes; lock.unlock()
    }

    func finishItem(bytes: Int64) {
        lock.lock()
        finishedBytes += bytes
        s.completedBytes = finishedBytes
        s.completedItems += 1
        lock.unlock()
    }
}

public struct CabinetError: LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

struct TransferCancelled: Error {}

func posixError(_ code: Int32, _ url: URL) -> NSError {
    NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [
        NSFilePathErrorKey: url.path,
        NSLocalizedDescriptionKey: "“\(url.lastPathComponent)”: \(String(cString: strerror(code)))",
    ])
}

/// Copies or moves files with byte-level progress and cancellation.
///
/// * Moves within one volume are a single `rename` — instant regardless of size.
/// * Copies use `copyfile(3)` with `COPYFILE_CLONE`, so on APFS files are cloned
///   (instant, no extra disk space) and only fall back to a real data copy when needed.
public final class FileTransfer: @unchecked Sendable {
    public let mode: TransferMode
    public let items: [TransferItem]
    public let progress = TransferProgress()

    private let lock = NSLock()
    private var _failures: [(url: URL, error: Error)] = []
    private var _completed: [TransferItem] = []

    /// Items that failed, with the reason. Read after `run()` returns.
    public var failures: [(url: URL, error: Error)] {
        lock.lock(); defer { lock.unlock() }
        return _failures
    }

    /// Top-level items that reached their destination.
    public var completed: [TransferItem] {
        lock.lock(); defer { lock.unlock() }
        return _completed
    }

    /// Called to get an existing item out of the way when `replaceExisting` is set.
    public var removeReplacedItem: (URL) throws -> Void = { url in
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }

    public init(mode: TransferMode, items: [TransferItem]) {
        self.mode = mode
        self.items = items
    }

    public func cancel() { progress.cancel() }

    /// Runs the whole operation synchronously. Call it on a background queue.
    public func run() {
        // 1. Measure, so the progress bar is accurate.
        var plans: [(item: TransferItem, rename: Bool)] = []
        var totalBytes: Int64 = 0
        var totalItems = 0
        for item in items {
            if progress.isCancelled { return }
            let rename = mode == .move && Self.sameVolume(item.source, item.destination.deletingLastPathComponent())
            plans.append((item, rename))
            progress.setCurrentName(item.source.lastPathComponent)
            if rename {
                totalItems += 1
            } else {
                let m = Self.measure(item.source)
                totalBytes += m.bytes
                totalItems += m.items
            }
        }
        progress.begin(totalBytes: totalBytes, totalItems: totalItems)

        // 2. Do the work.
        for (item, rename) in plans {
            if progress.isCancelled { break }
            progress.setCurrentName(item.source.lastPathComponent)
            do {
                if item.replaceExisting && itemExists(at: item.destination) {
                    try removeReplacedItem(item.destination)
                }
                if rename {
                    do {
                        try FileManager.default.moveItem(at: item.source, to: item.destination)
                        progress.finishItem(bytes: 0)
                    } catch where Self.isCrossDevice(error) {
                        try copyThenRemove(item)
                    }
                } else if mode == .move {
                    try copyThenRemove(item)
                } else {
                    try copyTree(item.source, item.destination)
                }
                record(completed: item)
            } catch is TransferCancelled {
                break
            } catch {
                record(failure: item.source, error)
            }
        }
    }

    private func copyThenRemove(_ item: TransferItem) throws {
        let before = failures.count
        try copyTree(item.source, item.destination)
        // Only delete the original when every file inside made it across.
        if failures.count == before {
            try FileManager.default.removeItem(at: item.source)
        } else {
            throw CabinetError("Some files inside “\(item.source.lastPathComponent)” couldn't be moved, so the original was kept.")
        }
    }

    private func record(failure url: URL, _ error: Error) {
        lock.lock(); _failures.append((url, error)); lock.unlock()
    }

    private func record(completed item: TransferItem) {
        lock.lock(); _completed.append(item); lock.unlock()
    }

    private func copyTree(_ src: URL, _ dst: URL) throws {
        if progress.isCancelled { throw TransferCancelled() }
        var st = stat()
        guard lstat(src.path, &st) == 0 else { throw posixError(errno, src) }

        if (st.st_mode & S_IFMT) == S_IFDIR {
            // Owner needs write access while we fill it; real permissions are applied afterwards.
            guard mkdir(dst.path, (st.st_mode & 0o7777) | 0o700) == 0 else { throw posixError(errno, dst) }
            progress.finishItem(bytes: 0)
            let children: [String]
            do {
                children = try FileManager.default.contentsOfDirectory(atPath: src.path)
            } catch {
                record(failure: src, error)
                children = []
            }
            for child in children {
                do {
                    try copyTree(src.appendingPathComponent(child), dst.appendingPathComponent(child))
                } catch let cancelled as TransferCancelled {
                    throw cancelled
                } catch {
                    record(failure: src.appendingPathComponent(child), error)
                }
            }
            // Permissions, dates, extended attributes and ACLs, once the contents are in place.
            _ = copyfile(src.path, dst.path, nil, copyfile_flags_t(COPYFILE_METADATA))
        } else {
            try copyFile(src, dst, size: Int64(st.st_size))
        }
    }

    private static let statusCallback: copyfile_callback_t = { what, stage, state, _, _, ctx in
        guard let ctx else { return COPYFILE_CONTINUE }
        let progress = Unmanaged<TransferProgress>.fromOpaque(ctx).takeUnretainedValue()
        if progress.isCancelled { return COPYFILE_QUIT }
        if what == COPYFILE_COPY_DATA && stage == COPYFILE_PROGRESS {
            var copied: off_t = 0
            if copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied) == 0 {
                progress.setCurrentFileBytes(Int64(copied))
            }
        }
        return COPYFILE_CONTINUE
    }

    private func copyFile(_ src: URL, _ dst: URL, size: Int64) throws {
        guard let state = copyfile_state_alloc() else { throw posixError(ENOMEM, src) }
        defer { copyfile_state_free(state) }
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(Self.statusCallback, to: UnsafeRawPointer.self))
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), Unmanaged.passUnretained(progress).toOpaque())

        let flags = copyfile_flags_t(COPYFILE_ALL | COPYFILE_EXCL | COPYFILE_NOFOLLOW | COPYFILE_CLONE)
        if copyfile(src.path, dst.path, state, flags) != 0 {
            let code = errno
            // Never delete something that was already there (EEXIST); otherwise clean up the partial copy.
            if code != EEXIST { unlink(dst.path) }
            if progress.isCancelled { throw TransferCancelled() }
            throw posixError(code, src)
        }
        progress.finishItem(bytes: size)
    }

    // MARK: - Helpers

    /// Total bytes and number of entries (files + folders) under `url`, without following symlinks.
    public static func measure(_ url: URL) -> (bytes: Int64, items: Int) {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return (0, 1) }
        guard (st.st_mode & S_IFMT) == S_IFDIR else { return (Int64(st.st_size), 1) }
        var bytes: Int64 = 0
        var items = 1
        let keys: [URLResourceKey] = [.fileSizeKey, .isDirectoryKey]
        if let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true }) {
            for case let child as URL in e {
                items += 1
                if let v = try? child.resourceValues(forKeys: Set(keys)), v.isDirectory != true {
                    bytes += Int64(v.fileSize ?? 0)
                }
            }
        }
        return (bytes, items)
    }

    public static func sameVolume(_ a: URL, _ b: URL) -> Bool {
        let va = (try? a.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier
        let vb = (try? b.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier
        guard let x = va as? NSObject, let y = vb as? NSObject else { return false }
        return x.isEqual(y)
    }

    static func isCrossDevice(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSPOSIXErrorDomain && ns.code == Int(EXDEV) { return true }
        if let u = ns.userInfo[NSUnderlyingErrorKey] as? NSError,
           u.domain == NSPOSIXErrorDomain, u.code == Int(EXDEV) { return true }
        return false
    }
}
