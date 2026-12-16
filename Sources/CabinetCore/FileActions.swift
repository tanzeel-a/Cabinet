import Darwin
import Foundation

/// Small, synchronous file actions. Each one is safe to call from any thread.
public enum FileActions {
    /// Renames in place. Never overwrites another item; case-only renames ("a.txt" → "A.txt") work too.
    @discardableResult
    public static func rename(_ url: URL, to newName: String) throws -> URL {
        if let problem = NameGenerator.validationError(for: newName) { throw CabinetError(problem) }
        let dest = url.deletingLastPathComponent().appendingPathComponent(newName)
        if dest.lastPathComponent == url.lastPathComponent { return url }

        let exists = itemExists(at: dest)
        if exists && !sameFile(url, dest) {
            throw CabinetError("There is already an item named “\(newName)” in this location.")
        }
        // RENAME_EXCL makes the no-overwrite rule atomic. A case-only rename on a
        // case-insensitive disk "exists" already (it's the same file), so use plain rename.
        let rc = exists ? Darwin.rename(url.path, dest.path)
                        : renamex_np(url.path, dest.path, UInt32(RENAME_EXCL))
        if rc != 0 { throw posixError(errno, url) }
        return dest
    }

    /// Creates "New folder", "New folder (2)", … in `directory`.
    public static func createFolder(in directory: URL, baseName: String = "New folder") throws -> URL {
        for _ in 0..<5 {
            let name = NameGenerator.uniqueName(base: baseName, ext: "", in: directory)
            let url = directory.appendingPathComponent(name)
            if mkdir(url.path, 0o755) == 0 { return url }
            if errno != EEXIST { throw posixError(errno, url) }
        }
        throw CabinetError("Couldn't create a new folder here.")
    }

    /// Creates an empty file such as "New Text Document.txt" in `directory`.
    public static func createFile(in directory: URL, base: String = "New Text Document", ext: String = ".txt") throws -> URL {
        for _ in 0..<5 {
            let name = NameGenerator.uniqueName(base: base, ext: ext, in: directory)
            let url = directory.appendingPathComponent(name)
            let fd = open(url.path, O_CREAT | O_EXCL | O_WRONLY, 0o644)
            if fd >= 0 { close(fd); return url }
            if errno != EEXIST { throw posixError(errno, url) }
        }
        throw CabinetError("Couldn't create a new file here.")
    }

    /// Moves items to the Trash. Returns where each one ended up (for undo) and what failed.
    public static func trash(_ urls: [URL]) -> (moved: [(original: URL, trashed: URL)], failures: [(url: URL, error: Error)]) {
        var moved: [(URL, URL)] = []
        var failures: [(URL, Error)] = []
        for url in urls {
            do {
                var result: NSURL?
                try FileManager.default.trashItem(at: url, resultingItemURL: &result)
                if let result { moved.append((url, result as URL)) }
            } catch {
                failures.append((url, error))
            }
        }
        return (moved, failures)
    }

    /// Deletes for good. No Trash, no undo.
    public static func deletePermanently(_ urls: [URL]) -> [(url: URL, error: Error)] {
        var failures: [(URL, Error)] = []
        for url in urls {
            do { try FileManager.default.removeItem(at: url) } catch { failures.append((url, error)) }
        }
        return failures
    }

    public static func sameFile(_ a: URL, _ b: URL) -> Bool {
        var sa = stat(), sb = stat()
        guard lstat(a.path, &sa) == 0, lstat(b.path, &sb) == 0 else { return false }
        return sa.st_dev == sb.st_dev && sa.st_ino == sb.st_ino
    }
}

/// Totals for the Properties window, computed incrementally.
public struct FolderTotals: Sendable {
    public var bytes: Int64 = 0
    public var bytesOnDisk: Int64 = 0
    public var files = 0
    public var folders = 0
    public init() {}
}

public enum FolderMeasurer {
    /// Walks `urls` recursively, reporting running totals through `update` every ~100 ms.
    /// Stops early when `isCancelled` returns true.
    public static func measure(_ urls: [URL], isCancelled: () -> Bool, update: (FolderTotals) -> Void) -> FolderTotals {
        var totals = FolderTotals()
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .totalFileAllocatedSizeKey]
        let keySet = Set(keys)
        var lastReport = Date()

        func add(_ v: URLResourceValues) {
            if v.isDirectory == true {
                totals.folders += 1
            } else {
                totals.files += 1
                totals.bytes += Int64(v.fileSize ?? 0)
                totals.bytesOnDisk += Int64(v.totalFileAllocatedSize ?? 0)
            }
        }

        for url in urls {
            guard let v = try? url.resourceValues(forKeys: keySet) else { continue }
            if v.isDirectory != true { add(v); continue }
            guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true }) else { continue }
            for case let child as URL in e {
                if isCancelled() { return totals }
                if let cv = try? child.resourceValues(forKeys: keySet) { add(cv) }
                if Date().timeIntervalSince(lastReport) > 0.1 {
                    lastReport = Date()
                    update(totals)
                }
            }
        }
        update(totals)
        return totals
    }
}
