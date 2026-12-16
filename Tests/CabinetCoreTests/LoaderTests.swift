import XCTest
@testable import CabinetCore

/// The fast getattrlistbulk loader must agree with Foundation's view of the same folder.
final class LoaderConsistencyTests: XCTestCase {
    func testBulkLoaderMatchesFoundation() throws {
        let dir = try TempDir()
        try dir.makeFile("a.txt", contents: "hello")
        try dir.makeFile(".hidden", contents: "x")
        try dir.makeFolder("Folder")
        try dir.makeFolder("Fake.app/Contents")
        try dir.makeFile("noext")
        try FileManager.default.createSymbolicLink(atPath: dir.url.appendingPathComponent("link").path, withDestinationPath: "Folder")
        let flagged = try dir.makeFile("flagged.txt")
        chflags(flagged.path, UInt32(UF_HIDDEN))

        for url in [dir.url, URL(fileURLWithPath: "/System/Library/CoreServices"), URL(fileURLWithPath: "/usr/bin")] {
            let fast = try DirectoryLoader.load(url)
            let slow = Dictionary(uniqueKeysWithValues: try DirectoryLoader.foundationList(url).map { ($0.name, $0) })
            XCTAssertEqual(fast.count, slow.count, url.path)
            for a in fast {
                let b = try XCTUnwrap(slow[a.name], a.name)
                XCTAssertEqual(a.isDirectory, b.isDirectory, a.name)
                XCTAssertEqual(a.isPackage, b.isPackage, a.name)
                XCTAssertEqual(a.isSymlink, b.isSymlink, a.name)
                XCTAssertEqual(a.isHidden, b.isHidden, a.name)
                XCTAssertEqual(a.linkTargetIsFolder, b.linkTargetIsFolder, a.name)
                if !a.isDirectory { XCTAssertEqual(a.size, b.size, a.name) }
                XCTAssertEqual(a.modified?.timeIntervalSince1970 ?? 0, b.modified?.timeIntervalSince1970 ?? 0, accuracy: 0.01, a.name)
            }
        }
        let items = Dictionary(uniqueKeysWithValues: try DirectoryLoader.load(dir.url).map { ($0.name, $0) })
        XCTAssertTrue(items["Fake.app"]!.isPackage)
        XCTAssertFalse(items["Fake.app"]!.isFolder)
        XCTAssertTrue(items["link"]!.isFolder)
        XCTAssertTrue(items["flagged.txt"]!.isHidden)
        XCTAssertEqual(TypeDescriptions.describe(items["Folder"]!), "Folder")
    }
}

final class SearchTests: XCTestCase {
    /// Searching from a path that goes through a symlink (like /tmp) must report results under
    /// that same path, so they line up with the folder shown on screen.
    func testResultsStayUnderTheGivenRoot() throws {
        let dir = try TempDir()
        try dir.makeFolder("Real/Sub")
        try dir.makeFile("Real/Sub/report.txt")
        try dir.makeFile("Real/readme.txt")
        let link = dir.url.appendingPathComponent("Link")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "Real")

        let done = expectation(description: "search finished")
        var found: [FileItem] = []
        let search = FileSearch(root: link, query: "*.txt", includeHidden: false)
        search.start { batch, finished, _ in
            found += batch
            if finished { done.fulfill() }
        }
        wait(for: [done], timeout: 10)

        XCTAssertEqual(Set(found.map(\.path)), [
            link.appendingPathComponent("readme.txt").path,
            link.appendingPathComponent("Sub/report.txt").path,
        ])
    }
}
