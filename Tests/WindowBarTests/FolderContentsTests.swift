import XCTest
@testable import WindowBar

final class FolderContentsTests: XCTestCase {
    private var root: URL!
    private let files = FileManager.default

    override func setUpWithError() throws {
        root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try files.removeItem(at: root)
    }

    @discardableResult
    private func add(_ path: String, date: TimeInterval = 1000) throws -> URL {
        let url = root.appendingPathComponent(path)
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: url)
        try files.setAttributes([.modificationDate: Date(timeIntervalSince1970: date)], ofItemAtPath: url.path)
        return url
    }

    func testListsAllVisibleItemsWithNaturalNumericOrder() throws {
        for i in (1...240).reversed() { try add("文稿 \(i).txt") }
        try add(".隐藏")
        try add("资料/子目录.txt")
        let items = try FolderContents.read(root).items.sorted(by: FolderSort.name.precedes)
        XCTAssertEqual(items.count, 241)
        XCTAssertTrue(items[0].isFolder)
        XCTAssertEqual(items[0].name, "资料")
        XCTAssertEqual(items[2].name, "文稿 2.txt")
        XCTAssertEqual(items.last?.name, "文稿 240.txt")
        XCTAssertEqual(items.last?.bytes, 5)
    }

    func testDateSortNewestFirstWithStableNameTieBreaker() throws {
        try add("3.txt", date: 2000)
        try add("2.txt", date: 2000)
        try add("1.txt", date: 1000)
        let files = try FolderContents.read(root).items.sorted(by: FolderSort.modified.precedes)
        XCTAssertEqual(files.map(\.name), ["2.txt", "3.txt", "1.txt"])
    }

    func testSearchScopeAndRelativePathForSameNames() throws {
        try add("Résumé 预算.PDF")
        try add("合同/甲方/Résumé 预算.PDF")
        try add("设计/预算.docx")
        let local = try FolderContents.read(root)
        XCTAssertEqual(local.matching("预算  resume").count, 1)
        let result = try FolderContents.read(root, query: "PDF 预算", recursive: true)
        XCTAssertEqual(result.items.count, 2)
        XCTAssertEqual(Set(result.items.map(\.parent)), ["", "合同/甲方"])
        XCTAssertEqual(try FolderContents.read(root, query: "  ", recursive: true).items.count, 3)
    }

    func testRecursiveSearchSkipsHiddenFoldersPackagesAndSymbolicLinks() throws {
        try add(".cache/secret.txt")
        try add("Hidden.app/Contents/secret.txt")
        try add("公开/visible.txt")
        try files.createSymbolicLink(at: root.appendingPathComponent("公开/回到根目录"), withDestinationURL: root)
        let found = try FolderContents.read(root, query: ".txt", recursive: true)
        XCTAssertEqual(found.items.map(\.name), ["visible.txt"])
        XCTAssertFalse(found.incomplete)
    }

    func testRecursiveSearchIncludesDeepAndLateMatchesBeforeSorting() throws {
        for i in 1...2100 {
            try Data().write(to: root.appendingPathComponent("报告-\(i).txt"))
        }
        let path = (1...13).map { "目录\($0)" }.joined(separator: "/")
        let latest = try add(path + "/最新报告.txt", date: Date().timeIntervalSince1970 + 60)
        let local = try FolderContents.read(root).matching("报告")
        XCTAssertEqual(local.count, 2100)
        var batches = [FolderEntry]()
        let result = try FolderContents.read(root, query: "报告", recursive: true) { batch in
            batches.append(contentsOf: batch)
        }
        XCTAssertFalse(batches.isEmpty)
        XCTAssertEqual(batches, Array(result.items.prefix(batches.count)))
        XCTAssertFalse(result.incomplete)
        XCTAssertEqual(result.items.count, 2101)
        XCTAssertEqual(Set(result.items.filter { $0.parent.isEmpty }.map(\.name)), Set(local.map(\.name)))
        let first = try XCTUnwrap(result.items.sorted(by: FolderSort.modified.precedes).first)
        XCTAssertEqual(first.parent, path)
        XCTAssertEqual(first.name, latest.lastPathComponent)
        let single = try FolderContents.read(root, query: "最新报告", recursive: true)
        XCTAssertEqual(single.items.map(\.parent), [path])
        XCTAssertFalse(single.incomplete)
    }

    func testEmptyFolderIsNotAReadError() throws {
        XCTAssertTrue(try FolderContents.read(root).items.isEmpty)
        XCTAssertThrowsError(try FolderContents.read(root.appendingPathComponent("missing"))) {
            XCTAssertTrue(FolderContents.failureMessage($0).contains("找不到"))
        }
        XCTAssertTrue(FolderContents.failureMessage(CocoaError(.fileReadNoPermission)).contains("权限"))
    }

    func testUnreadableSubfolderLeavesAccessibleResults() throws {
        try add("可读.txt")
        let locked = try add("受限/文件.txt").deletingLastPathComponent()
        try files.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path) }
        guard !files.isReadableFile(atPath: locked.path) else { throw XCTSkip("process bypasses file permissions") }
        XCTAssertThrowsError(try FolderContents.read(locked)) {
            XCTAssertTrue(FolderContents.failureMessage($0).contains("权限"))
        }
        let results = try FolderContents.read(root, query: "txt", recursive: true)
        XCTAssertTrue(results.incomplete)
        XCTAssertEqual(results.items.map(\.name), ["可读.txt"])
    }
}
