import XCTest
@testable import ResearchDesk

private final class ListingFixture: @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [String: Int] = [:]
    private var cancellations: [String: PreviewCancellation] = [:]
    func count(_ path: String) -> Int { lock.lock(); defer { lock.unlock() }; return calls[path] ?? 0 }
    func cancelled(_ path: String) -> Bool {
        lock.lock(); let token = cancellations[path]; lock.unlock()
        guard let token else { return false }
        do { try token.check(); return false } catch { return true }
    }
    func list(_ project: Project, _ path: String, _ token: PreviewCancellation) -> (RemoteListing?, String) {
        lock.lock(); calls[path, default: 0] += 1; cancellations[path] = token; lock.unlock()
        if path.hasSuffix("/slow") {
            for _ in 0..<200 {
                do { try token.check() } catch { return (nil, "Cancelled") }
                Thread.sleep(forTimeInterval: 0.005)
            }
        }
        return (RemoteListing(path: path, entries: [RemoteEntry(name: "file.txt", directory: false)]), "")
    }
}

final class FileBrowserResponsivenessTests: XCTestCase {
    @MainActor
    func testFolderRequestsCoalesceCancelAndReuseCachedListingsImmediately() async throws {
        let fixture = ListingFixture()
        let project = Project(name: "Fixture", path: "/workspace")
        let browser = FileBrowserModel(project: project, listDirectory: fixture.list)
        func wait(_ condition: () -> Bool) async throws {
            for _ in 0..<200 {
                if condition() { return }
                try await Task.sleep(for: .milliseconds(5))
            }
            XCTFail("Folder request did not settle")
        }
        try await wait { !browser.loading }
        XCTAssertEqual(fixture.count("/workspace"), 1)
        browser.load("/workspace/slow")
        browser.load("/workspace/slow")
        try await wait { fixture.count("/workspace/slow") == 1 }
        let started = Date()
        browser.load("/workspace/fast")
        try await wait { !browser.loading }
        XCTAssertEqual(browser.directory, "/workspace/fast")
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.5, "The new folder must not wait behind the old slow request")
        XCTAssertTrue(fixture.cancelled("/workspace/slow"))
        XCTAssertEqual(fixture.count("/workspace/slow"), 1)
        browser.load("/workspace")
        XCTAssertFalse(browser.loading, "Cached folders must be available synchronously")
        XCTAssertEqual(browser.entries.first?.name, "file.txt")
        XCTAssertEqual(fixture.count("/workspace"), 1)
        browser.load("/workspace", force: true)
        try await wait { !browser.loading }
        XCTAssertEqual(fixture.count("/workspace"), 2, "Refresh must still load current folder contents")
    }

    func testCancelledCommandsStopRatherThanQueueingBehindNewFolderRequests() async {
        let cancellation = PreviewCancellation()
        let started = Date()
        let task = Task.detached { Command.run("/bin/sleep", ["10"], cancellation: cancellation) }
        try? await Task.sleep(for: .milliseconds(100))
        cancellation.cancel()
        let result = await task.value
        XCTAssertEqual(result.2, -1)
        XCTAssertEqual(result.1, "Cancelled")
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
    }

    func testPreviewCacheReusesDecodedFilesAndInvalidatesChangedFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("notes.txt")
        try "original".write(to: file, atomically: true, encoding: .utf8)
        let project = Project(name: "Cache", path: root.path)
        let first = try FilePreviewLoader.load(project: project, path: file.path, cancellation: PreviewCancellation())
        let second = try FilePreviewLoader.load(project: project, path: file.path, cancellation: PreviewCancellation())
        XCTAssertTrue(first === second)
        XCTAssertTrue(FilePreviewLoader.cached(project: project, path: file.path) === first)
        try "changed contents".write(to: file, atomically: true, encoding: .utf8)
        let changed = try FilePreviewLoader.load(project: project, path: file.path, cancellation: PreviewCancellation())
        XCTAssertFalse(first === changed)
        XCTAssertEqual(changed.content?.text, "changed contents")
        let refreshed = try FilePreviewLoader.load(project: project, path: file.path, force: true, cancellation: PreviewCancellation())
        XCTAssertFalse(changed === refreshed)
    }

    func testPreviewCacheIsBoundedAndTextRenderingDoesNotConsumeWholeLargeFiles() throws {
        let cache = FilePreviewCache(capacity: 2, byteLimit: 100, lifetime: 30)
        func payload(_ cost: Int) -> LoadedFilePreview { let value = LoadedFilePreview(); value.cost = cost; return value }
        let first = payload(40), second = payload(40)
        let now = Date()
        cache.insert(first, for: "first", version: "1", now: now)
        cache.insert(second, for: "second", version: "1", now: now)
        XCTAssertTrue(cache.value(for: "first", version: "1", now: now) === first)
        cache.insert(payload(40), for: "third", version: "1", now: now)
        XCTAssertNil(cache.value(for: "second", version: "1", now: now))
        XCTAssertNil(cache.value(for: "first", version: "changed", now: now))
        XCTAssertNil(cache.value(for: "third", version: "1", now: now.addingTimeInterval(31)))
        cache.insert(payload(101), for: "too large", version: "1")
        XCTAssertNil(cache.value(for: "too large", version: "1"))
        let source = String(repeating: "🌙 long line\n", count: 40_000)
        let content = PreviewContent(data: Data(source.utf8), extension: "md", textLimit: FilePreviewLoader.textLimit)
        XCTAssertTrue(content.textWasTruncated)
        XCTAssertEqual(content.text, String(source.prefix(FilePreviewLoader.textLimit)))
        XCTAssertEqual(content.text?.count, FilePreviewLoader.textLimit)
    }
}

extension FileBrowserResponsivenessTests {
    func testLargeLogsReadOnlyAPrefixAndKeepUTF8Valid() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("large.log")
        // Force the transfer's byte boundary into the middle of a multibyte scalar.
        let source = "a" + String(repeating: "🌙", count: 210_000)
        try source.write(to: file, atomically: true, encoding: .utf8)
        let project = Project(name: "Large log", path: root.path)
        let loaded = try FilePreviewLoader.load(project: project, path: file.path, cancellation: PreviewCancellation())
        XCTAssertTrue(loaded.content?.textWasTruncated == true)
        XCTAssertEqual(loaded.content?.text, String(source.prefix(FilePreviewLoader.textLimit)))
        XCTAssertFalse(loaded.content?.text?.contains("�") == true)
        let large = root.appendingPathComponent("oversized.log")
        FileManager.default.createFile(atPath: large.path, contents: nil)
        let handle = try FileHandle(forWritingTo: large)
        try handle.write(contentsOf: Data("Beginning of a large log\n".utf8))
        try handle.write(contentsOf: Data(repeating: 0x61, count: 1_000_000))
        try handle.truncate(atOffset: 20_000_000)
        try handle.close()
        let copy = root.appendingPathComponent("prefix.txt")
        try FileBrowserIO.copyFile(project, path: large.path, to: copy, prefix: 25)
        XCTAssertEqual(try Data(contentsOf: copy), Data("Beginning of a large log\n".utf8))
        XCTAssertEqual(try large.resourceValues(forKeys: [.fileSizeKey]).fileSize, 20_000_000)
        let largePreview = try FilePreviewLoader.load(project: project, path: large.path, cancellation: PreviewCancellation())
        XCTAssertTrue(largePreview.content?.textWasTruncated == true)
        XCTAssertTrue(largePreview.content?.text?.hasPrefix("Beginning of a large log\n") == true)
        XCTAssertEqual(largePreview.content?.text?.count, FilePreviewLoader.textLimit)
    }
}
