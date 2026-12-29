import XCTest
@testable import ResearchDesk

final class QuickChatTokenUsageTests: XCTestCase {
    func testReportedInputCategoriesRemainSeparate() throws {
        let event: [String: Any] = ["type": "result", "usage": [
            "input_tokens": 2, "cache_read_input_tokens": 11445,
            "cache_creation_input_tokens": 561, "output_tokens": 4
        ], "modelUsage": ["haiku": ["inputTokens": 9999]]]
        XCTAssertEqual(QuickChatTokenUsage.reported(by: event),
                       .init(freshInput: 2, cachedInput: 11445, cacheWrite: 561, output: 4))
    }

    func testModelTotalsAreFallbackAndMissingCountsStayUnknown() {
        let event: [String: Any] = ["type": "result", "modelUsage": [
            "haiku": ["inputTokens": 15, "cacheReadInputTokens": 2000, "cacheCreationInputTokens": 0, "outputTokens": 25]
        ]]
        XCTAssertEqual(QuickChatTokenUsage.reported(by: event),
                       .init(freshInput: 15, cachedInput: 2000, cacheWrite: 0, output: 25))
        XCTAssertEqual(QuickChatTokenUsage.reported(by: ["type": "result", "usage": ["input_tokens": 50]]),
                       .init(freshInput: 50, cachedInput: nil, cacheWrite: nil, output: nil))
        XCTAssertNil(QuickChatTokenUsage.reported(by: ["type": "result", "result": "An answer with no usage"]))
    }

    func testAssistantUsageAndInvalidCounts() {
        let message: [String: Any] = ["usage": ["input_tokens": -1, "cache_read_input_tokens": true,
                                                 "cache_creation_input_tokens": 0, "output_tokens": 2]]
        XCTAssertEqual(QuickChatTokenUsage.reported(by: ["type": "assistant", "message": message]),
                       .init(freshInput: nil, cachedInput: nil, cacheWrite: 0, output: 2))
        XCTAssertNil(QuickChatTokenUsage.reported(by: ["type": "assistant", "isSidechain": true, "message": message]))
    }
}
