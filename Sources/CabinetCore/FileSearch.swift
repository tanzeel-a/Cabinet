import Darwin
import Foundation

/// Name matching used by both the instant filter and the deep search.
/// Plain text matches anywhere in the name, ignoring case and accents.
/// `*` and `?` switch to wildcard matching ("*.pdf", "IMG_????.jpg").
public struct NameMatcher: Sendable {
    public let query: String
    private let folded: String
    private let pattern: String?

    public init(_ query: String) {
        self.query = query.trimmingCharacters(in: .whitespaces)
        self.folded = self.query.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        self.pattern = (self.query.contains("*") || self.query.contains("?")) ? self.query : nil
    }

    public var isEmpty: Bool { query.isEmpty }

    public func matches(_ name: String) -> Bool {
        if let pattern {
            return fnmatch(pattern, name, FNM_CASEFOLD) == 0
        }
        return name.range(of: folded, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }
}

/// Recursive search below a folder. Streams results in batches so the list fills
/// in while the walk continues; cancel at any time.
public final class FileSearch: @unchecked Sendable {
    public let root: URL
    public let matcher: NameMatcher
    public let includeHidden: Bool
    public let limit: Int

    private let lock = NSLock()
    private var cancelled = false

    public init(root: URL, query: String, includeHidden: Bool, limit: Int = 10_000) {
        self.root = root
        self.matcher = NameMatcher(query)
        self.includeHidden = includeHidden
        self.limit = limit
    }

    public var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }

    public func cancel() {
        lock.lock(); cancelled = true; lock.unlock()
    }

    /// `onBatch` is called on the main queue with new results; `finished` is true on the last call.
    public func start(onBatch: @escaping (_ items: [FileItem], _ finished: Bool, _ hitLimit: Bool) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            var pending: [FileItem] = []
            var total = 0
            var lastFlush = Date()
            var options: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
            if !includeHidden { options.insert(.skipsHiddenFiles) }

            // Walk the real folder (the enumerator won't descend into a symlinked root, and it
            // reports /tmp as /private/tmp), then report results under the root as the caller
            // named it, so paths line up with the folder on screen.
            let resolvedRoot = realPath(root.path)
            let enumerator = FileManager.default.enumerator(
                at: URL(fileURLWithPath: resolvedRoot, isDirectory: true),
                includingPropertiesForKeys: [.isHiddenKey], options: options,
                errorHandler: { _, _ in true }
            )
            let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"
            let resolvedPrefix = resolvedRoot.hasSuffix("/") ? resolvedRoot : resolvedRoot + "/"
            var hitLimit = false
            while let found = enumerator?.nextObject() as? URL {
                if isCancelled { return }
                guard matcher.matches(found.lastPathComponent) else { continue }
                var url = found
                let path = found.path
                if !path.hasPrefix(rootPath), path.hasPrefix(resolvedPrefix) {
                    url = URL(fileURLWithPath: rootPath + path.dropFirst(resolvedPrefix.count))
                }
                guard let item = FileItem.load(url) else { continue }
                pending.append(item)
                total += 1
                if total >= limit { hitLimit = true; break }
                if pending.count >= 500 || Date().timeIntervalSince(lastFlush) > 0.15 {
                    let batch = pending
                    pending.removeAll(keepingCapacity: true)
                    lastFlush = Date()
                    DispatchQueue.main.async { if !self.isCancelled { onBatch(batch, false, false) } }
                }
            }
            let batch = pending
            DispatchQueue.main.async { if !self.isCancelled { onBatch(batch, true, hitLimit) } }
        }
    }
}

/// The canonical path with every symlink resolved, keeping /private (unlike URL's resolver).
func realPath(_ path: String) -> String {
    guard let resolved = realpath(path, nil) else { return path }
    defer { free(resolved) }
    return String(cString: resolved)
}
