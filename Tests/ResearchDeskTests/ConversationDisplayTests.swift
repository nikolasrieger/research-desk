import XCTest
@testable import ResearchDesk

final class ConversationDisplayTests: XCTestCase {
    func testAppContextIsHiddenWithoutChangingTheSource() {
        let source = "Explain this\n<research-desk-job-registration>internal instructions</research-desk-job-registration>"
        XCTAssertEqual(ConversationDisplay.instruction(source), "Explain this")
        XCTAssertTrue(source.contains("internal instructions"))
        XCTAssertEqual(ConversationDisplay.instruction("Use <example>hello</example>"), "Use <example>hello</example>")
    }
    func testNotificationsShowSummaryInsteadOfTransportMetadata() {
        let source = "<task-notification><task-id>123</task-id><summary>Export complete &amp; saved</summary></task-notification>"
        XCTAssertEqual(ConversationDisplay.instruction(source), "Export complete & saved")
        XCTAssertTrue(ConversationDisplay.isBackgroundUpdate(source))
        XCTAssertEqual(ConversationDisplay.instruction("<task-notification>unknown payload</task-notification>"), "Background task update")
    }
    func testContinuationTitleUsesNewInstructions() {
        XCTAssertEqual(ConversationDisplay.title("Continue from old session\nNew instructions:\nReview the chart"), "Review the chart")
    }
}
