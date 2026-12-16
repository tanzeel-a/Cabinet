import XCTest
@testable import CabinetCore

final class NaturalSortTests: XCTestCase {
    func testNumbersSortByValue() {
        let names = ["file10.txt", "file2.txt", "File1.txt", "file02b.txt", "file2a.txt"]
        let sorted = names.sorted { NaturalSort.compare($0, $1) < 0 }
        XCTAssertEqual(sorted, ["File1.txt", "file2.txt", "file2a.txt", "file02b.txt", "file10.txt"])
    }

    func testCaseAndAccentInsensitive() {
        XCTAssertEqual(NaturalSort.compare("École", "ecole"), 0)
        XCTAssertLessThan(NaturalSort.compare("apple", "Banana"), 0)
    }

    func testFoldersFirst() {
        let dir = try! TempDir()
        try! dir.makeFile("b.txt")
        try! dir.makeFolder("z-folder")
        try! dir.makeFile("a.txt")
        let items = try! DirectoryLoader.load(dir.url)
        let sorted = FileSorter.sort(items, by: FileSortOrder())
        XCTAssertEqual(sorted.map(\.name), ["z-folder", "a.txt", "b.txt"])
        let bySizeDesc = FileSorter.sort(items, by: FileSortOrder(column: .size, ascending: false, foldersFirst: false))
        XCTAssertEqual(bySizeDesc.count, 3)
    }
}

final class NamingTests: XCTestCase {
    func testSplit() {
        XCTAssertEqual(NameGenerator.split("photo.jpeg", isFolder: false).base, "photo")
        XCTAssertEqual(NameGenerator.split("photo.jpeg", isFolder: false).ext, ".jpeg")
        XCTAssertEqual(NameGenerator.split(".bashrc", isFolder: false).ext, "")
        XCTAssertEqual(NameGenerator.split("my.folder", isFolder: true).ext, "")
        XCTAssertEqual(NameGenerator.split("trailing.", isFolder: false).ext, "")
    }

    func testCopyAndKeepBothNames() throws {
        let dir = try TempDir()
        try dir.makeFile("report.pdf")
        XCTAssertEqual(NameGenerator.copyName(for: "report.pdf", isFolder: false, in: dir.url), "report - Copy.pdf")
        try dir.makeFile("report - Copy.pdf")
        XCTAssertEqual(NameGenerator.copyName(for: "report.pdf", isFolder: false, in: dir.url), "report - Copy (2).pdf")
        XCTAssertEqual(NameGenerator.keepBothName(for: "report.pdf", isFolder: false, in: dir.url), "report (2).pdf")
        XCTAssertEqual(NameGenerator.keepBothName(for: "report.pdf", isFolder: false, in: dir.url, reserved: ["report (2).pdf"]), "report (3).pdf")
    }

    func testNewFolderNames() throws {
        let dir = try TempDir()
        let a = try FileActions.createFolder(in: dir.url)
        let b = try FileActions.createFolder(in: dir.url)
        XCTAssertEqual(a.lastPathComponent, "New folder")
        XCTAssertEqual(b.lastPathComponent, "New folder (2)")
        let f = try FileActions.createFile(in: dir.url)
        XCTAssertEqual(f.lastPathComponent, "New Text Document.txt")
    }

    func testRename() throws {
        let dir = try TempDir()
        let a = try dir.makeFile("a.txt")
        try dir.makeFile("b.txt")
        XCTAssertThrowsError(try FileActions.rename(a, to: "b.txt"))
        XCTAssertThrowsError(try FileActions.rename(a, to: "bad/name"))
        XCTAssertThrowsError(try FileActions.rename(a, to: "  "))
        let renamed = try FileActions.rename(a, to: "A.txt")
        XCTAssertEqual(renamed.lastPathComponent, "A.txt")
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.url.path).sorted()
        XCTAssertEqual(names, ["A.txt", "b.txt"])
    }

    func testMatcher() {
        XCTAssertTrue(NameMatcher("rep").matches("Report.pdf"))
        XCTAssertTrue(NameMatcher("*.PDF").matches("report.pdf"))
        XCTAssertFalse(NameMatcher("*.pdf").matches("report.pdf.zip"))
        XCTAssertTrue(NameMatcher("cafe").matches("Café menu.txt"))
    }
}

final class TransferTests: XCTestCase {
    func testCopyTreeWithProgress() throws {
        let src = try TempDir(), dst = try TempDir()
        try src.makeFolder("Project")
        try src.makeFile("Project/readme.md", contents: String(repeating: "x", count: 10_000))
        try src.makeFolder("Project/sub")
        try src.makeFile("Project/sub/data.bin", contents: String(repeating: "y", count: 200_000))
        let plan = try XCTUnwrap(TransferPlanner.plan(sources: [src.url.appendingPathComponent("Project")], into: dst.url, mode: .copy) { _, _ in .cancel })
        let transfer = FileTransfer(mode: .copy, items: plan.items)
        transfer.run()
        XCTAssertTrue(transfer.failures.isEmpty, "\(transfer.failures)")
        let copied = dst.url.appendingPathComponent("Project/sub/data.bin")
        XCTAssertEqual(try Data(contentsOf: copied).count, 200_000)
        XCTAssertTrue(itemExists(at: src.url.appendingPathComponent("Project/sub/data.bin")))
        let snap = transfer.progress.snapshot()
        XCTAssertEqual(snap.completedBytes, snap.totalBytes)
        XCTAssertEqual(snap.totalBytes, 210_000)
    }

    func testMoveSameVolumeIsRename() throws {
        let dir = try TempDir()
        let f = try dir.makeFile("note.txt", contents: "hello")
        try dir.makeFolder("dest")
        let plan = try XCTUnwrap(TransferPlanner.plan(sources: [f], into: dir.url.appendingPathComponent("dest"), mode: .move) { _, _ in .cancel })
        let t = FileTransfer(mode: .move, items: plan.items)
        t.run()
        XCTAssertTrue(t.failures.isEmpty)
        XCTAssertFalse(itemExists(at: f))
        XCTAssertEqual(try String(contentsOf: dir.url.appendingPathComponent("dest/note.txt"), encoding: .utf8), "hello")
    }

    func testPasteCopyIntoSameFolderMakesCopyName() throws {
        let dir = try TempDir()
        let f = try dir.makeFile("note.txt")
        let plan = try XCTUnwrap(TransferPlanner.plan(sources: [f], into: dir.url, mode: .copy) { _, _ in .cancel })
        XCTAssertEqual(plan.items.map { $0.destination.lastPathComponent }, ["note - Copy.txt"])
        let movePlan = try XCTUnwrap(TransferPlanner.plan(sources: [f], into: dir.url, mode: .move) { _, _ in .cancel })
        XCTAssertTrue(movePlan.items.isEmpty)
    }

    func testConflicts() throws {
        let a = try TempDir(), b = try TempDir()
        let f = try a.makeFile("same.txt", contents: "new")
        try b.makeFile("same.txt", contents: "old")

        let skip = try XCTUnwrap(TransferPlanner.plan(sources: [f], into: b.url, mode: .copy) { _, _ in .skip })
        XCTAssertTrue(skip.items.isEmpty)
        XCTAssertEqual(skip.skipped.count, 1)

        XCTAssertNil(try TransferPlanner.plan(sources: [f], into: b.url, mode: .copy) { _, _ in .cancel })

        let both = try XCTUnwrap(TransferPlanner.plan(sources: [f], into: b.url, mode: .copy) { _, _ in .keepBoth })
        XCTAssertEqual(both.items.first?.destination.lastPathComponent, "same (2).txt")

        let replace = try XCTUnwrap(TransferPlanner.plan(sources: [f], into: b.url, mode: .copy) { _, _ in .replace })
        let t = FileTransfer(mode: .copy, items: replace.items)
        var removed: [URL] = []
        t.removeReplacedItem = { url in removed.append(url); try FileManager.default.removeItem(at: url) }
        t.run()
        XCTAssertTrue(t.failures.isEmpty)
        XCTAssertEqual(removed.count, 1)
        XCTAssertEqual(try String(contentsOf: b.url.appendingPathComponent("same.txt"), encoding: .utf8), "new")
    }

    func testCannotCopyFolderIntoItself() throws {
        let dir = try TempDir()
        let folder = try dir.makeFolder("A")
        let inner = try dir.makeFolder("A/B")
        XCTAssertThrowsError(try TransferPlanner.plan(sources: [folder], into: inner, mode: .copy) { _, _ in .cancel })
        XCTAssertThrowsError(try TransferPlanner.plan(sources: [folder], into: folder, mode: .move) { _, _ in .cancel })
    }

    func testSymlinkCopiedAsLink() throws {
        let src = try TempDir(), dst = try TempDir()
        try src.makeFile("target.txt", contents: "t")
        let link = src.url.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "target.txt")
        let t = FileTransfer(mode: .copy, items: [TransferItem(source: link, destination: dst.url.appendingPathComponent("link.txt"))])
        t.run()
        XCTAssertTrue(t.failures.isEmpty, "\(t.failures)")
        let dest = try FileManager.default.destinationOfSymbolicLink(atPath: dst.url.appendingPathComponent("link.txt").path)
        XCTAssertEqual(dest, "target.txt")
    }
}

/// A temporary folder deleted when the test object goes away.
final class TempDir {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("CabinetTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    @discardableResult
    func makeFile(_ path: String, contents: String = "") throws -> URL {
        let u = url.appendingPathComponent(path)
        try contents.write(to: u, atomically: false, encoding: .utf8)
        return u
    }

    @discardableResult
    func makeFolder(_ path: String) throws -> URL {
        let u = url.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
}
