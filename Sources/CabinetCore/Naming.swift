import Foundation
import UniformTypeIdentifiers

/// Windows-style names for new and duplicated items:
/// "New folder", "New folder (2)", "report - Copy.pdf", "report - Copy (2).pdf".
public enum NameGenerator {
    /// Splits "photo.jpeg" into ("photo", ".jpeg"). Folders and dot-files have no extension.
    public static func split(_ name: String, isFolder: Bool) -> (base: String, ext: String) {
        guard !isFolder,
              let dot = name.lastIndex(of: "."),
              dot != name.startIndex,
              name.index(after: dot) != name.endIndex
        else { return (name, "") }
        return (String(name[..<dot]), String(name[dot...]))
    }

    /// First free name in `directory` built from `base` + `ext`, trying
    /// "base.ext", "base (2).ext", "base (3).ext", …
    /// `reserved` holds names already promised to other items in the same operation.
    public static func uniqueName(base: String, ext: String, in directory: URL, reserved: Set<String> = []) -> String {
        var candidate = base + ext
        var n = 2
        while isTaken(candidate, in: directory, reserved: reserved) {
            candidate = "\(base) (\(n))\(ext)"
            n += 1
        }
        return candidate
    }

    /// Name for "keep both" when an item called `name` already exists in `directory`.
    public static func keepBothName(for name: String, isFolder: Bool, in directory: URL, reserved: Set<String> = []) -> String {
        let (base, ext) = split(name, isFolder: isFolder)
        var n = 2
        var candidate = "\(base) (\(n))\(ext)"
        while isTaken(candidate, in: directory, reserved: reserved) {
            n += 1
            candidate = "\(base) (\(n))\(ext)"
        }
        return candidate
    }

    /// Name for a copy pasted into the folder the original lives in.
    public static func copyName(for name: String, isFolder: Bool, in directory: URL, reserved: Set<String> = []) -> String {
        let (base, ext) = split(name, isFolder: isFolder)
        return uniqueName(base: "\(base) - Copy", ext: ext, in: directory, reserved: reserved)
    }

    private static func isTaken(_ name: String, in directory: URL, reserved: Set<String>) -> Bool {
        if reserved.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) { return true }
        return itemExists(at: directory.appendingPathComponent(name))
    }

    /// Returns a user-facing problem with a proposed file name, or nil if it is fine.
    public static func validationError(for name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "A file name can't be empty." }
        if name.contains("/") { return "A file name can't contain “/”." }
        if name == "." || name == ".." { return "“\(name)” is reserved by the system." }
        if name.utf8.count > 255 { return "That name is too long." }
        return nil
    }
}

/// Human-readable "Type" column text, cached per content type.
public enum TypeDescriptions {
    private static let lock = NSLock()
    private static var cache: [String: String] = [:]

    public static func describe(_ item: FileItem) -> String {
        if item.isSymlink { return item.linkTargetIsFolder ? "Folder alias" : "Alias" }
        if item.isDirectory && !item.isPackage { return "Folder" }
        let key = item.contentType?.identifier ?? "ext:" + item.fileExtension.lowercased()
        lock.lock()
        if let hit = cache[key] { lock.unlock(); return hit }
        lock.unlock()

        var text: String
        if let type = item.contentType, let desc = type.localizedDescription, !desc.isEmpty, !type.isDynamic {
            text = desc.prefix(1).uppercased() + desc.dropFirst()
        } else if !item.fileExtension.isEmpty {
            text = item.fileExtension.dropFirst().uppercased() + " File"
        } else {
            text = "Document"
        }
        if item.isAlias && !item.isSymlink { text = "Alias" }

        lock.lock()
        cache[key] = text
        lock.unlock()
        return text
    }
}

public enum Formatters {
    private static let byteFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowsNonnumericFormatting = false
        return f
    }()

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true
        return f
    }()

    private static let longDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .full
        f.timeStyle = .medium
        return f
    }()

    private static let countFormatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f
    }()

    public static func size(_ bytes: Int64) -> String { byteFormatter.string(fromByteCount: bytes) }
    public static func date(_ date: Date?) -> String { date.map(dateFormatter.string(from:)) ?? "" }
    public static func longDate(_ date: Date?) -> String { date.map(longDateFormatter.string(from:)) ?? "—" }
    public static func count(_ n: Int) -> String { countFormatter.string(from: NSNumber(value: n)) ?? "\(n)" }

    /// "1 item" / "12 items"
    public static func items(_ n: Int) -> String { plural(n, "item") }

    /// "1 file" / "1,204 files"
    public static func plural(_ n: Int, _ noun: String) -> String { "\(count(n)) \(n == 1 ? noun : noun + "s")" }
}
