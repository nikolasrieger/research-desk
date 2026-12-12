import XCTest
@testable import ResearchDesk

final class ConversationReadingTests: XCTestCase {
    func testRepliesFollowOnlyAtTail() {
        let first = UUID(), second = UUID(), third = UUID()
        var state = ConversationReadingState()
        XCTAssertTrue(state.update([first]))
        state.followsTail = false
        XCTAssertFalse(state.update([first, second]))
        XCTAssertEqual(state.firstUnread, second)
        XCTAssertFalse(state.update([first, second, third]))
        XCTAssertEqual(state.firstUnread, second)
        XCTAssertEqual(state.unreadCount, 2)
        state.reachedTail()
        XCTAssertEqual(state.unreadCount, 0)
        XCTAssertTrue(state.followsTail)
    }

    func testReloadResetsObsoleteUnreadBoundary() {
        var state = ConversationReadingState()
        let first = UUID()
        _ = state.update([first])
        state.followsTail = false
        _ = state.update([first, UUID()])
        XCTAssertTrue(state.update([UUID()]))
        XCTAssertNil(state.firstUnread)
    }

    func testUnchangedHistoryPreservesReadingState() {
        let ids = [UUID(), UUID()]
        var state = ConversationReadingState()
        _ = state.update(ids)
        state.followsTail = false
        state.activeReply = ids[0]
        XCTAssertFalse(state.update(ids))
        XCTAssertFalse(state.followsTail)
        XCTAssertEqual(state.activeReply, ids[0])
        XCTAssertEqual(state.unreadCount, 0)
    }
}
