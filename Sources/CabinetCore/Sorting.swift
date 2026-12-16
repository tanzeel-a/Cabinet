import Foundation

/// Natural ("logical") string ordering, like Windows Explorer:
/// "file2" sorts before "file10", case and accents are ignored.
///
/// Keys are computed once per item, so comparisons are plain integer loops
/// and sorting 100k names stays fast.
public enum NaturalSort {
    public static func key(_ string: String) -> [UInt16] {
        Array(string.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).utf16)
    }

    @inline(__always)
    private static func isDigit(_ c: UInt16) -> Bool { c >= 48 && c <= 57 }

    /// Returns a negative number, zero, or a positive number.
    public static func compare(_ a: [UInt16], _ b: [UInt16]) -> Int {
        let n = a.count, m = b.count
        var i = 0, j = 0
        while i < n && j < m {
            let ca = a[i], cb = b[j]
            if isDigit(ca) && isDigit(cb) {
                var si = i; while si < n && a[si] == 48 { si += 1 }
                var sj = j; while sj < m && b[sj] == 48 { sj += 1 }
                var ei = si; while ei < n && isDigit(a[ei]) { ei += 1 }
                var ej = sj; while ej < m && isDigit(b[ej]) { ej += 1 }
                let la = ei - si, lb = ej - sj
                if la != lb { return la < lb ? -1 : 1 }
                var k = 0
                while k < la {
                    let x = a[si + k], y = b[sj + k]
                    if x != y { return x < y ? -1 : 1 }
                    k += 1
                }
                i = ei; j = ej
            } else {
                if ca != cb { return ca < cb ? -1 : 1 }
                i += 1; j += 1
            }
        }
        if i < n { return 1 }
        if j < m { return -1 }
        return 0
    }

    public static func compare(_ a: String, _ b: String) -> Int {
        compare(key(a), key(b))
    }
}

public enum SortColumn: String, CaseIterable, Sendable {
    case name, dateModified, dateCreated, kind, size, location

    public var title: String {
        switch self {
        case .name: return "Name"
        case .dateModified: return "Date modified"
        case .dateCreated: return "Date created"
        case .kind: return "Type"
        case .size: return "Size"
        case .location: return "Folder"
        }
    }
}

public struct FileSortOrder: Equatable, Sendable {
    public var column: SortColumn
    public var ascending: Bool
    public var foldersFirst: Bool

    public init(column: SortColumn = .name, ascending: Bool = true, foldersFirst: Bool = true) {
        self.column = column
        self.ascending = ascending
        self.foldersFirst = foldersFirst
    }
}

public enum FileSorter {
    public static func sort(_ items: [FileItem], by order: FileSortOrder) -> [FileItem] {
        // Secondary text keys are computed once per item (and once per distinct string),
        // then the sort compares plain integer arrays by index.
        var textKeys: [[UInt16]] = []
        if order.column == .kind || order.column == .location {
            var cache: [String: [UInt16]] = [:]
            textKeys.reserveCapacity(items.count)
            for item in items {
                let text = order.column == .kind
                    ? TypeDescriptions.describe(item)
                    : (item.path as NSString).deletingLastPathComponent
                if let hit = cache[text] {
                    textKeys.append(hit)
                } else {
                    let key = NaturalSort.key(text)
                    cache[text] = key
                    textKeys.append(key)
                }
            }
        }

        @inline(__always) func byName(_ a: FileItem, _ b: FileItem) -> Int {
            let c = NaturalSort.compare(a.sortKey, b.sortKey)
            if c != 0 { return c }
            return a.name < b.name ? -1 : (a.name == b.name ? 0 : 1)
        }

        let column = order.column
        var indices = Array(items.indices)
        indices.sort { i, j in
            let a = items[i], b = items[j]
            if order.foldersFirst && a.isFolder != b.isFolder {
                return a.isFolder
            }
            var c: Int
            switch column {
            case .name:
                c = byName(a, b)
            case .dateModified:
                let da = a.modified ?? .distantPast, db = b.modified ?? .distantPast
                c = da == db ? 0 : (da < db ? -1 : 1)
            case .dateCreated:
                let da = a.created ?? .distantPast, db = b.created ?? .distantPast
                c = da == db ? 0 : (da < db ? -1 : 1)
            case .size:
                c = a.size == b.size ? 0 : (a.size < b.size ? -1 : 1)
            case .kind, .location:
                c = NaturalSort.compare(textKeys[i], textKeys[j])
            }
            if !order.ascending { c = -c }
            if c == 0 { c = byName(a, b) }
            return c < 0
        }
        return indices.map { items[$0] }
    }
}
