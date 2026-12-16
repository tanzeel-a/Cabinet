import AppKit
import CabinetCore

/// Runs file operations for one browser tab: asks about name clashes, shows progress for
/// long copies, reports errors, and registers Undo (⌘Z) for everything it can reverse.
final class OperationsCoordinator {
    weak var browser: BrowserViewController?

    private var window: NSWindow? { browser?.view.window }
    private var undoManager: UndoManager? { window?.undoManager }

    // MARK: - Copy / move

    /// Copies or moves `sources` into `directory`, prompting on name clashes.
    func transfer(_ sources: [URL], to directory: URL, mode: TransferMode, fromCut: Bool = false) {
        guard !sources.isEmpty else { return }
        var applyToAll: ConflictChoice?
        let several = sources.count > 1
        let plan: TransferPlan?
        do {
            plan = try TransferPlanner.plan(sources: sources, into: directory, mode: mode) { [weak self] source, existing in
                if let applyToAll { return applyToAll }
                let (choice, all) = self?.askAboutConflict(source: source, existing: existing, offerApplyToAll: several) ?? (.cancel, false)
                if all { applyToAll = choice }
                return choice
            }
        } catch {
            present(error)
            return
        }
        guard let plan, !plan.items.isEmpty else { return }

        let transfer = FileTransfer(mode: mode, items: plan.items)
        let progress = ProgressWindowController(transfer: transfer, mode: mode, destination: directory, parent: window)
        progress.showAfterDelay(0.4)
        // Undo is only offered for moves that stay on one disk (instant to reverse).
        let reversibleMove = mode == .move && plan.items.allSatisfy {
            !$0.replaceExisting && FileTransfer.sameVolume($0.source, directory)
        }

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            transfer.run()
            DispatchQueue.main.async {
                progress.finish()
                self?.transferFinished(transfer, mode: mode, fromCut: fromCut, reversibleMove: reversibleMove)
            }
        }
    }

    private func transferFinished(_ transfer: FileTransfer, mode: TransferMode, fromCut: Bool, reversibleMove: Bool) {
        let done = transfer.completed
        if fromCut && !done.isEmpty { FileClipboard.shared.finishCut() }

        if !done.isEmpty {
            if mode == .copy {
                registerUndoCreate(done.map(\.destination), actionName: "Copy")
            } else if reversibleMove {
                registerUndoMove(done.map { (from: $0.source, to: $0.destination) }, actionName: "Move")
            }
        }

        if !transfer.failures.isEmpty && !transfer.progress.isCancelled {
            reportFailures(transfer.failures, verb: mode == .copy ? "copied" : "moved")
        }
        browser?.operationFinished(selecting: done.map(\.destination))
    }

    private func askAboutConflict(source: URL, existing: URL, offerApplyToAll: Bool) -> (ConflictChoice, Bool) {
        let alert = NSAlert()
        let name = existing.lastPathComponent
        let folder = PlaceNames.displayName(existing.deletingLastPathComponent())
        alert.messageText = "“\(name)” already exists in “\(folder)”"
        alert.informativeText = """
        Existing: \(Self.describe(existing))
        New:        \(Self.describe(source))

        Replacing moves the existing item to the Trash.
        """
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Keep Both")
        alert.addButton(withTitle: "Replace")
        alert.addButton(withTitle: "Skip")
        alert.addButton(withTitle: "Cancel")
        if offerApplyToAll {
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = "Do this for all conflicts"
        }
        alert.icon = IconProvider.shared.icon(forPath: existing.path, size: 64)
        let response = alert.runModal()
        let all = alert.suppressionButton?.state == .on
        switch response {
        case .alertFirstButtonReturn: return (.keepBoth, all)
        case .alertSecondButtonReturn: return (.replace, all)
        case .alertThirdButtonReturn: return (.skip, all)
        default: return (.cancel, false)
        }
    }

    private static func describe(_ url: URL) -> String {
        guard let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]) else { return "—" }
        let size = v.isDirectory == true ? "folder" : Formatters.size(Int64(v.fileSize ?? 0))
        return "\(size), modified \(Formatters.date(v.contentModificationDate))"
    }

    // MARK: - Trash & delete

    func trash(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = FileActions.trash(urls)
            DispatchQueue.main.async {
                guard let self else { return }
                if !result.moved.isEmpty {
                    self.registerUndoMove(result.moved.map { (from: $0.original, to: $0.trashed) }, actionName: "Move to Trash")
                }
                if !result.failures.isEmpty {
                    let names = result.failures.prefix(3).map { "“\($0.url.lastPathComponent)”" }.joined(separator: ", ")
                    let alert = NSAlert()
                    alert.messageText = result.failures.count == 1
                        ? "\(names) can't be moved to the Trash. Delete it immediately?"
                        : "\(result.failures.count) items can't be moved to the Trash. Delete them immediately?"
                    alert.informativeText = "This volume may not have a Trash. You can't undo this action.\n\n\(result.failures[0].error.localizedDescription)"
                    alert.alertStyle = .critical
                    alert.addButton(withTitle: "Delete")
                    alert.addButton(withTitle: "Cancel")
                    alert.buttons[0].hasDestructiveAction = true
                    if alert.runModal() == .alertFirstButtonReturn {
                        self.deletePermanently(result.failures.map(\.url), confirm: false)
                    }
                }
                self.browser?.operationFinished(selecting: nil)
            }
        }
    }

    func deletePermanently(_ urls: [URL], confirm: Bool = true) {
        guard !urls.isEmpty else { return }
        if confirm {
            let alert = NSAlert()
            alert.messageText = urls.count == 1
                ? "Permanently delete “\(urls[0].lastPathComponent)”?"
                : "Permanently delete these \(urls.count) items?"
            alert.informativeText = "They won't go to the Trash. You can't undo this action."
            alert.alertStyle = .critical
            alert.addButton(withTitle: "Delete")
            alert.addButton(withTitle: "Cancel")
            alert.buttons[0].hasDestructiveAction = true
            alert.buttons[0].keyEquivalent = ""
            alert.buttons[1].keyEquivalent = "\r"
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        browser?.setBusy(true)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let failures = FileActions.deletePermanently(urls)
            DispatchQueue.main.async {
                self?.browser?.setBusy(false)
                if !failures.isEmpty { self?.reportFailures(failures, verb: "deleted") }
                self?.browser?.operationFinished(selecting: nil)
            }
        }
    }

    // MARK: - Rename & create

    /// Returns the new URL, or nil if the rename was refused or failed.
    func rename(_ url: URL, to newName: String, isFolder: Bool) -> URL? {
        let oldExt = NameGenerator.split(url.lastPathComponent, isFolder: isFolder).ext
        let newExt = NameGenerator.split(newName, isFolder: isFolder).ext
        if !isFolder && Settings.shared.showExtensions && !oldExt.isEmpty && oldExt.lowercased() != newExt.lowercased() {
            let alert = NSAlert()
            alert.messageText = "Change the file name extension?"
            alert.informativeText = "If you change a file name extension from “\(oldExt)” to “\(newExt.isEmpty ? "(none)" : newExt)”, the file might open in a different app or become unusable."
            alert.addButton(withTitle: "Keep \(oldExt)")
            alert.addButton(withTitle: newExt.isEmpty ? "Remove" : "Use \(newExt)")
            if alert.runModal() == .alertFirstButtonReturn { return nil }
        }
        do {
            let newURL = try FileActions.rename(url, to: newName)
            registerUndoMove([(from: url, to: newURL)], actionName: "Rename")
            return newURL
        } catch {
            present(error)
            return nil
        }
    }

    func newFolder(in directory: URL) -> URL? {
        do {
            let url = try FileActions.createFolder(in: directory)
            registerUndoCreate([url], actionName: "New Folder")
            return url
        } catch {
            present(error)
            return nil
        }
    }

    func newTextDocument(in directory: URL) -> URL? {
        do {
            let url = try FileActions.createFile(in: directory)
            registerUndoCreate([url], actionName: "New Text Document")
            return url
        } catch {
            present(error)
            return nil
        }
    }

    // MARK: - Zip

    func compress(_ urls: [URL]) {
        guard let first = urls.first else { return }
        let dir = first.deletingLastPathComponent()
        guard urls.allSatisfy({ $0.deletingLastPathComponent().path == dir.path }) else {
            present(CabinetError("Items from different folders can't be compressed together."))
            return
        }
        let isFolder = (try? first.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
        let base = urls.count == 1 ? NameGenerator.split(first.lastPathComponent, isFolder: isFolder).base : "Archive"
        let zipURL = dir.appendingPathComponent(NameGenerator.uniqueName(base: base, ext: ".zip", in: dir))

        let process = Process()
        if urls.count == 1 {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            process.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", first.path, zipURL.path]
        } else {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
            process.currentDirectoryURL = dir
            process.arguments = ["-r", "-y", "-q", zipURL.path] + urls.map(\.lastPathComponent) + ["-x", "*.DS_Store"]
        }
        run(process, busyText: "Compressing…") { [weak self] ok in
            if ok {
                self?.registerUndoCreate([zipURL], actionName: "Compress")
                self?.browser?.operationFinished(selecting: [zipURL])
            } else {
                try? FileManager.default.removeItem(at: zipURL)
                self?.present(CabinetError("Couldn't create “\(zipURL.lastPathComponent)”."))
            }
        }
    }

    func extract(_ zip: URL) {
        let dir = zip.deletingLastPathComponent()
        let base = (zip.lastPathComponent as NSString).deletingPathExtension
        let dest = dir.appendingPathComponent(NameGenerator.uniqueName(base: base, ext: "", in: dir))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", zip.path, dest.path]
        run(process, busyText: "Extracting…") { [weak self] ok in
            if ok {
                self?.registerUndoCreate([dest], actionName: "Extract")
                self?.browser?.operationFinished(selecting: [dest])
            } else {
                self?.present(CabinetError("Couldn't extract “\(zip.lastPathComponent)”. The archive may be damaged or use an unsupported format."))
            }
        }
    }

    private func run(_ process: Process, busyText: String, completion: @escaping (Bool) -> Void) {
        browser?.setBusy(true, message: busyText)
        process.terminationHandler = { [weak self] p in
            let ok = p.terminationStatus == 0
            DispatchQueue.main.async {
                self?.browser?.setBusy(false)
                completion(ok)
            }
        }
        do {
            try process.run()
        } catch {
            browser?.setBusy(false)
            present(error)
        }
    }

    // MARK: - Undo

    /// Undo puts each item back where it came from; redo moves it again.
    func registerUndoMove(_ pairs: [(from: URL, to: URL)], actionName: String) {
        guard let undoManager, !pairs.isEmpty else { return }
        undoManager.registerUndo(withTarget: self) { target in
            var reversed: [(from: URL, to: URL)] = []
            for pair in pairs {
                do {
                    try FileManager.default.moveItem(at: pair.to, to: pair.from)
                    reversed.append((from: pair.to, to: pair.from))
                } catch {
                    target.present(error)
                }
            }
            target.registerUndoMove(reversed, actionName: actionName)
            target.browser?.operationFinished(selecting: reversed.map(\.to))
        }
        undoManager.setActionName(actionName)
    }

    /// Undo of something newly created (copy, new folder…) moves it to the Trash.
    func registerUndoCreate(_ urls: [URL], actionName: String) {
        guard let undoManager, !urls.isEmpty else { return }
        undoManager.registerUndo(withTarget: self) { target in
            let result = FileActions.trash(urls)
            result.failures.first.map { target.present($0.error) }
            target.registerUndoMove(result.moved.map { (from: $0.original, to: $0.trashed) }, actionName: actionName)
            target.browser?.operationFinished(selecting: nil)
        }
        undoManager.setActionName(actionName)
    }

    // MARK: - Errors

    func present(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = (error as? CabinetError)?.message ?? error.localizedDescription
        if let reason = (error as NSError).localizedFailureReason, !(error is CabinetError) {
            alert.informativeText = reason
        }
        alert.alertStyle = .warning
        if let window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    private func reportFailures(_ failures: [(url: URL, error: Error)], verb: String) {
        let alert = NSAlert()
        alert.messageText = failures.count == 1
            ? "“\(failures[0].url.lastPathComponent)” couldn't be \(verb)."
            : "\(failures.count) items couldn't be \(verb)."
        var lines = failures.prefix(8).map { "• \($0.url.lastPathComponent): \(($0.error as? CabinetError)?.message ?? $0.error.localizedDescription)" }
        if failures.count > 8 { lines.append("…and \(failures.count - 8) more.") }
        alert.informativeText = lines.joined(separator: "\n")
        alert.alertStyle = .warning
        if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }
}
