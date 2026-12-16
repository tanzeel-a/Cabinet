import Darwin
import Foundation
import UniformTypeIdentifiers

/// One entry in a folder listing. Immutable snapshot of the item's metadata
/// at the time the folder was read.
public final class FileItem: Hashable, @unchecked Sendable {
    public let url: URL
    public let path: String
    /// File-system name, always including the extension.
    public let name: String
    /// True for real directories, including packages such as `.app` bundles.
    public let isDirectory: Bool
    public let isPackage: Bool
    public let isSymlink: Bool
    /// True for symlinks and Finder aliases.
    public let isAlias: Bool
    public let isHidden: Bool
    /// True when this is a symlink whose target is a folder.
    public let linkTargetIsFolder: Bool
    /// Logical size in bytes; `-1` for folders.
    public let size: Int64
    public let modified: Date?
    public let created: Date?
    public let contentType: UTType?
    /// Pre-computed key for fast natural ("file2" < "file10") sorting.
    public let sortKey: [UInt16]

    /// Something the browser navigates into rather than opening with an app.
    public var isFolder: Bool { (isDirectory && !isPackage) || linkTargetIsFolder }

    public var nameWithoutExtension: String { NameGenerator.split(name, isFolder: isFolder).base }
    public var fileExtension: String { NameGenerator.split(name, isFolder: isFolder).ext }

    public init(path: String, name: String, isDirectory: Bool, isPackage: Bool, isSymlink: Bool,
                isAlias: Bool, isHidden: Bool, size: Int64, modified: Date?, created: Date?,
                contentType: UTType?) {
        self.path = path
        self.url = URL(fileURLWithPath: path, isDirectory: isDirectory)
        self.name = name
        self.isDirectory = isDirectory
        self.isPackage = isPackage
        self.isSymlink = isSymlink
        self.isAlias = isAlias || isSymlink
        self.isHidden = isHidden
        self.size = isDirectory ? -1 : size
        self.modified = modified
        self.created = created
        self.contentType = contentType
        self.sortKey = NaturalSort.key(name)
        if isSymlink {
            var st = stat()
            if stat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR {
                let target = URL(fileURLWithPath: path).resolvingSymlinksInPath()
                self.linkTargetIsFolder = !((try? target.resourceValues(forKeys: [.isPackageKey]).isPackage) ?? false)
            } else {
                self.linkTargetIsFolder = false
            }
        } else {
            self.linkTargetIsFolder = false
        }
    }

    public convenience init(url: URL, values: URLResourceValues) {
        let isDir = values.isDirectory ?? false
        self.init(path: url.path, name: url.lastPathComponent, isDirectory: isDir,
                  isPackage: values.isPackage ?? false, isSymlink: values.isSymbolicLink ?? false,
                  isAlias: values.isAliasFile ?? false, isHidden: values.isHidden ?? url.lastPathComponent.hasPrefix("."),
                  size: Int64(values.fileSize ?? 0), modified: values.contentModificationDate,
                  created: values.creationDate, contentType: values.contentType)
    }

    /// Reads a single item's metadata from disk.
    public static func load(_ url: URL) -> FileItem? {
        guard let values = try? url.resourceValues(forKeys: Set(DirectoryLoader.resourceKeys)) else { return nil }
        return FileItem(url: url, values: values)
    }

    public static func == (lhs: FileItem, rhs: FileItem) -> Bool { lhs.path == rhs.path }
    public func hash(into hasher: inout Hasher) { hasher.combine(path) }
}

/// Fast folder listing.
///
/// Uses `getattrlistbulk(2)`, which returns name, type, size, dates and flags for many
/// entries per system call — several times faster than asking Foundation for each file's
/// resource values. Falls back to `FileManager` on file systems that don't support it.
public enum DirectoryLoader {
    public static let resourceKeys: [URLResourceKey] = [
        .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .isAliasFileKey, .isHiddenKey,
        .fileSizeKey, .contentModificationDateKey, .creationDateKey, .contentTypeKey,
    ]

    public static func load(_ directory: URL) throws -> [FileItem] {
        let dirPath = directory.path
        // At the root of the sealed system volume, entries like /Users and /Applications are
        // firmlinks; Foundation reports the real folders' dates, so use it for these ~20 items.
        if dirPath == "/" { return try foundationList(directory) }
        let fd = open(dirPath, O_RDONLY | O_DIRECTORY)
        guard fd >= 0 else { throw posixError(errno, directory) }
        defer { close(fd) }
        if let items = bulkList(fd: fd, dirPath: dirPath) {
            return items
        }
        return try foundationList(directory)
    }

    static func foundationList(_ directory: URL) throws -> [FileItem] {
        let urls = try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: resourceKeys, options: []
        )
        let keySet = Set(resourceKeys)
        return urls.compactMap { url in
            (try? url.resourceValues(forKeys: keySet)).map { FileItem(url: url, values: $0) }
        }
    }

    // Attribute bits, spelled out so the layout below is easy to check against getattrlist(2).
    private static let cmnName: UInt32 = 0x0000_0001
    private static let cmnObjType: UInt32 = 0x0000_0008
    private static let cmnCrTime: UInt32 = 0x0000_0200
    private static let cmnModTime: UInt32 = 0x0000_0400
    private static let cmnFndrInfo: UInt32 = 0x0000_4000
    private static let cmnAccessMask: UInt32 = 0x0002_0000
    private static let cmnFlags: UInt32 = 0x0004_0000
    private static let cmnError: UInt32 = 0x2000_0000
    private static let cmnReturnedAttrs: UInt32 = 0x8000_0000
    private static let fileDataLength: UInt32 = 0x0000_0200

    private static let vDir: UInt32 = 2
    private static let vLnk: UInt32 = 5
    private static let finderIsAlias: UInt16 = 0x8000
    private static let finderHasBundle: UInt16 = 0x2000

    static func bulkList(fd: Int32, dirPath: String) -> [FileItem]? {
        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.commonattr = cmnReturnedAttrs | cmnName | cmnError | cmnObjType | cmnCrTime
            | cmnModTime | cmnFndrInfo | cmnAccessMask | cmnFlags
        request.fileattr = fileDataLength

        let bufferSize = 256 * 1024
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 16)
        defer { buffer.deallocate() }

        let prefix = dirPath.hasSuffix("/") ? dirPath : dirPath + "/"
        var items: [FileItem] = []

        while true {
            let count = getattrlistbulk(fd, &request, buffer, bufferSize, 0)
            if count < 0 { return items.isEmpty ? nil : items }
            if count == 0 { break }

            var entry = UnsafeRawPointer(buffer)
            for _ in 0..<count {
                let length = Int(entry.loadUnaligned(as: UInt32.self))
                defer { entry += length }
                var cur = entry + 4
                let returned = cur.loadUnaligned(as: attribute_set_t.self)
                cur += MemoryLayout<attribute_set_t>.size

                if returned.commonattr & cmnError != 0 {
                    let err = cur.loadUnaligned(as: UInt32.self)
                    cur += 4
                    if err != 0 { continue }
                }
                guard returned.commonattr & cmnName != 0 else { continue }
                let nameRef = cur.loadUnaligned(as: attrreference_t.self)
                let name = String(cString: (cur + Int(nameRef.attr_dataoffset)).assumingMemoryBound(to: CChar.self))
                cur += MemoryLayout<attrreference_t>.size

                var objType: UInt32 = 0
                if returned.commonattr & cmnObjType != 0 {
                    objType = cur.loadUnaligned(as: UInt32.self); cur += 4
                }
                var created: Date?
                if returned.commonattr & cmnCrTime != 0 {
                    created = date(cur.loadUnaligned(as: timespec.self)); cur += MemoryLayout<timespec>.size
                }
                var modified: Date?
                if returned.commonattr & cmnModTime != 0 {
                    modified = date(cur.loadUnaligned(as: timespec.self)); cur += MemoryLayout<timespec>.size
                }
                var finderFlags: UInt16 = 0
                if returned.commonattr & cmnFndrInfo != 0 {
                    finderFlags = UInt16(bigEndian: (cur + 8).loadUnaligned(as: UInt16.self)); cur += 32
                }
                var mode: UInt32 = 0
                if returned.commonattr & cmnAccessMask != 0 {
                    mode = cur.loadUnaligned(as: UInt32.self); cur += 4
                }
                var flags: UInt32 = 0
                if returned.commonattr & cmnFlags != 0 {
                    flags = cur.loadUnaligned(as: UInt32.self); cur += 4
                }
                var size: Int64 = 0
                if returned.fileattr & fileDataLength != 0 {
                    size = cur.loadUnaligned(as: Int64.self); cur += 8
                }

                let isDir = objType == vDir
                let isLink = objType == vLnk
                let ext = NameGenerator.split(name, isFolder: false).ext
                var isPackage = false
                var type: UTType?
                if isDir {
                    let info = TypeCache.lookup(ext, directory: true)
                    isPackage = info.isPackage || (finderFlags & finderHasBundle != 0 && !ext.isEmpty)
                    type = isPackage ? info.type : .folder
                } else if isLink {
                    type = .symbolicLink
                } else if ext.isEmpty && mode & 0o111 != 0 {
                    type = .unixExecutable
                } else {
                    type = ext.isEmpty ? .data : TypeCache.lookup(ext, directory: false).type
                }

                items.append(FileItem(
                    path: prefix + name, name: name, isDirectory: isDir, isPackage: isPackage,
                    isSymlink: isLink, isAlias: finderFlags & finderIsAlias != 0 && !isDir,
                    isHidden: name.hasPrefix(".") || flags & UInt32(UF_HIDDEN) != 0,
                    size: size, modified: modified, created: created, contentType: type
                ))
            }
        }
        return items
    }

    @inline(__always)
    private static func date(_ ts: timespec) -> Date {
        Date(timeIntervalSince1970: TimeInterval(ts.tv_sec) + TimeInterval(ts.tv_nsec) / 1_000_000_000)
    }

    /// Lists only the sub-folders of `directory` (used by the navigation tree).
    public static func subfolders(of directory: URL, includeHidden: Bool) -> [URL] {
        guard let items = try? load(directory) else { return [] }
        return items
            .filter { $0.isDirectory && !$0.isPackage && (includeHidden || !$0.isHidden) }
            .sorted { NaturalSort.compare($0.sortKey, $1.sortKey) < 0 }
            .map(\.url)
    }
}

/// Extension → type lookups are expensive; there are only a few hundred distinct ones.
enum TypeCache {
    private static let lock = NSLock()
    private static var cache: [String: (type: UTType?, isPackage: Bool)] = [:]

    static func lookup(_ ext: String, directory: Bool) -> (type: UTType?, isPackage: Bool) {
        if ext.isEmpty { return (nil, false) }
        let lower = ext.lowercased()
        let key = (directory ? "d" : "f") + lower
        lock.lock()
        if let hit = cache[key] { lock.unlock(); return hit }
        lock.unlock()
        // Without `conformingTo`, UTType assumes a data file, so "app" wouldn't map to an app bundle.
        let type = UTType(filenameExtension: String(lower.dropFirst()), conformingTo: directory ? .directory : .data)
        let value = (type, directory && (type?.conforms(to: .package) ?? false))
        lock.lock(); cache[key] = value; lock.unlock()
        return value
    }
}

/// Exists check that does not follow symlinks (so broken links still count).
public func itemExists(at url: URL) -> Bool {
    var st = stat()
    return lstat(url.path, &st) == 0
}
