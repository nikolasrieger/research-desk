import XCTest
@testable import ResearchDesk

final class ClaudeUsageTests: XCTestCase {
    func testProviderQuotaFormats() throws {
        let codex = try AgentUsageReader.parseCodex(Data(#"{"rateLimits":{"primary":{"usedPercent":25,"resetsAt":1800000000},"secondary":{"usedPercent":65}}}"#.utf8))
        XCTAssertEqual(codex.map(\.used), [25, 65])
        XCTAssertNotNil(codex.first?.reset)
        let agy = try AgentUsageReader.parseAntigravity(Data(#"{"command":{"data":{"groups":[{"name":"Gemini Models","buckets":[{"name":"Weekly Limit Remaining","remaining_fraction":0.75,"reset_time":"2026-12-09T17:44:54Z"}]}]}}}"#.utf8))
        XCTAssertEqual(agy.first?.used, 25)
        XCTAssertNotNil(agy.first?.reset)
        XCTAssertThrowsError(try AgentUsageReader.parseAntigravity(Data("{}".utf8)))
    }
    func testOldAndNewUsageFormats() throws {
        let old = try ClaudeUsageReading.parse(Data(#"{"five_hour":{"utilization":25,"resets_at":"2026-11-04T01:00:00Z"},"seven_day":{"utilization":43,"resets_at":"2026-11-07T01:00:00.126414+00:00"}}"#.utf8))
        XCTAssertEqual(old.session?.remaining, 75)
        XCTAssertEqual(old.weekly?.remaining, 57)
        XCTAssertNotNil(old.session?.resetsAt)
        XCTAssertNotNil(old.weekly?.resetsAt)
        let new = try ClaudeUsageReading.parse(Data(#"{"limits":[{"kind":"session","percent":120},{"kind":"weekly_all","percent":0}]}"#.utf8))
        XCTAssertEqual(new.session?.remaining, 0)
        XCTAssertEqual(new.weekly?.remaining, 100)
        let missing = try ClaudeUsageReading.parse(Data(#"{"seven_day":{"utilization":50}}"#.utf8))
        XCTAssertNil(missing.session)
        XCTAssertThrowsError(try ClaudeUsageReading.parse(Data("{}".utf8)))
    }
}
