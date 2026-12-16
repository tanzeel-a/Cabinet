import Foundation

public enum ConflictChoice: Sendable {
    case replace, keepBoth, skip, cancel
}

public struct TransferPlan: Sendable {
    public var items: [TransferItem] = []
    public var skipped: [URL] = []
}

/// Turns "paste these files into that folder" into an exact list of source → destination
/// pairs, applying Windows rules:
/// * pasting a copy into the folder it came from makes "name - Copy"
/// * moving an item into the folder it is already in does nothing
/// * name clashes are resolved by the caller (Replace / Keep both / Skip)
public enum TransferPlanner {
    /// Returns nil when the user cancelled while resolving a conflict.
    public static func plan(
        sources: [URL],
        into directory: URL,
        mode: TransferMode,
        resolve: (_ source: URL, _ existing: URL) -> ConflictChoice
    ) throws -> TransferPlan? {
        var plan = TransferPlan()
        var reserved = Set<String>()
        let dir = directory.resolvingSymlinksInPath()
        let dirKey = dir.path.lowercased()

        for original in sources {
            let name = original.lastPathComponent
            let parent = original.deletingLastPathComponent().resolvingSymlinksInPath()
            let src = parent.appendingPathComponent(name)
            let srcKey = src.path.lowercased()

            if dirKey == srcKey || dirKey.hasPrefix(srcKey + "/") {
                throw CabinetError("Can't put “\(name)” inside itself. The destination folder is a subfolder of the source folder.")
            }

            // Packages such as "Notes.app" keep their extension at the end: "Notes - Copy.app".
            let isFolder = isDirectory(src)
                && ((try? src.resourceValues(forKeys: [.isPackageKey]).isPackage) ?? false) == false

            if parent.path.lowercased() == dirKey {
                if mode == .move { continue }
                let copyName = NameGenerator.copyName(for: name, isFolder: isFolder, in: dir, reserved: reserved)
                reserved.insert(copyName)
                plan.items.append(TransferItem(source: src, destination: dir.appendingPathComponent(copyName)))
                continue
            }

            var target = dir.appendingPathComponent(name)
            let clashesWithPlanned = reserved.contains { $0.caseInsensitiveCompare(name) == .orderedSame }
            if clashesWithPlanned || itemExists(at: target) {
                var choice = resolve(src, target)
                // Two sources with the same name: the second can't replace the first.
                if choice == .replace && clashesWithPlanned { choice = .keepBoth }
                switch choice {
                case .replace:
                    let targetKey = target.path.lowercased()
                    if srcKey.hasPrefix(targetKey + "/") {
                        throw CabinetError("“\(name)” can't be replaced because it contains the item being copied.")
                    }
                    plan.items.append(TransferItem(source: src, destination: target, replaceExisting: true))
                case .keepBoth:
                    let newName = NameGenerator.keepBothName(for: name, isFolder: isFolder, in: dir, reserved: reserved)
                    target = dir.appendingPathComponent(newName)
                    plan.items.append(TransferItem(source: src, destination: target))
                case .skip:
                    plan.skipped.append(src)
                    continue
                case .cancel:
                    return nil
                }
            } else {
                plan.items.append(TransferItem(source: src, destination: target))
            }
            reserved.insert(target.lastPathComponent)
        }
        return plan
    }

    static func isDirectory(_ url: URL) -> Bool {
        var st = stat()
        return lstat(url.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
    }
}
