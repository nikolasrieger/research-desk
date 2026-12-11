import XCTest
import Combine
@testable import ResearchDesk

final class PerformanceIsolationTests: XCTestCase {
    @MainActor
    func testDraftTypingDoesNotPublishConversationChanges() {
        let session = BriefAgentModel(project: Project(name: "Test", path: "/tmp"))
        var conversationChanges = 0
        var draftChanges = 0
        let conversation = session.objectWillChange.sink { conversationChanges += 1 }
        let draft = session.draft.objectWillChange.sink { draftChanges += 1 }
        session.instruction = "First"
        session.instruction = "Second"
        XCTAssertEqual(session.instruction, "Second")
        XCTAssertEqual(conversationChanges, 0)
        XCTAssertEqual(draftChanges, 2)
        withExtendedLifetime((conversation, draft)) {}
    }

    @MainActor
    func testNotesOnlyNotifyTheEditedProject() throws {
        let domain = "ResearchDesk.PerformanceTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let model = DeskModel(defaults: defaults, loadWorkspace: false)
        let first = Project(name: "First", path: "/tmp/first")
        let second = Project(name: "Second", path: "/tmp/second")
        let firstNote = model.note(for: first)
        let secondNote = model.note(for: second)
        var deskChanges = 0
        var otherChanges = 0
        let desk = model.objectWillChange.sink { deskChanges += 1 }
        let other = secondNote.objectWillChange.sink { otherChanges += 1 }
        model.setNote("Edited", for: first)
        XCTAssertEqual(firstNote.text, "Edited")
        XCTAssertEqual(secondNote.text, "")
        XCTAssertEqual(deskChanges, 0)
        XCTAssertEqual(otherChanges, 0)
        model.flushNotes()
        withExtendedLifetime((desk, other)) {}
    }

    func testDirectoryCacheExpiresEvictsAndInvalidates() {
        var cache = DirectoryListingCache(capacity: 2, lifetime: 15)
        let now = Date(timeIntervalSince1970: 100)
        func listing(_ path: String) -> RemoteListing { RemoteListing(path: path, entries: []) }
        cache.insert(listing("/a"), for: "/a", now: now)
        cache.insert(listing("/b"), for: "/b", now: now)
        XCTAssertNotNil(cache.value(for: "/a", now: now))
        cache.insert(listing("/c"), for: "/c", now: now)
        XCTAssertNil(cache.value(for: "/b", now: now))
        XCTAssertNil(cache.value(for: "/a", now: now.addingTimeInterval(15)))
        cache.removeAll()
        XCTAssertNil(cache.value(for: "/c", now: now))
    }

    func testTableCacheReusesMeasurementsAndDistinguishesCellBoundaries() {
        let cache = RenderWorkCache()
        var measurements = 0
        func measure() -> [CGFloat] { measurements += 1; return [CGFloat(measurements)] }
        XCTAssertEqual(cache.tableWidths([["a", "bc"]], measure: measure), [1])
        XCTAssertEqual(cache.tableWidths([["a", "bc"]], measure: measure), [1])
        XCTAssertEqual(cache.tableWidths([["ab", "c"]], measure: measure), [2])
        XCTAssertEqual(cache.tableWidths([["a"], ["bc"]], measure: measure), [3])
        XCTAssertEqual(cache.diffLines("+one\n-two\n"), ["+one", "-two", ""])
        XCTAssertEqual(cache.diffLines("changed"), ["changed"])
    }

    @MainActor
    func testBrowserEvictsLeastRecentlyUsedTabAndRecreatesIt() {
        let store = BrowserWebViewStore(capacity: 2)
        let first = UUID(), second = UUID(), third = UUID()
        let original = store.view(for: first).0
        _ = store.view(for: second)
        XCTAssertTrue(store.view(for: first).0 === original)
        _ = store.view(for: third)
        XCTAssertEqual(store.retainedIDs, [first, third])
        XCTAssertTrue(store.view(for: second).1)
        XCTAssertEqual(store.retainedIDs, [third, second])
        store.remove(second)
        XCTAssertEqual(store.retainedIDs, [third])
    }
}
