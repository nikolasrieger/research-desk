import XCTest
@testable import ResearchDesk

final class ArtifactHistoryTests: XCTestCase {
    func testRecentsArePerProjectPersistentDeduplicatedAndRemovable() throws {
        let suite = "researchdesk.artifacts.tests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = Project(name: "One", path: "/one"), second = Project(name: "Two", path: "/two")
        ArtifactHistory.remember("/one/report.html", project: first, defaults: defaults)
        ArtifactHistory.remember("https://claude.ai/artifacts/abc", project: first, defaults: defaults)
        ArtifactHistory.remember("/one/report.html", project: first, defaults: defaults)
        ArtifactHistory.remember("/two/report.html", project: second, defaults: defaults)
        XCTAssertEqual(ArtifactHistory.load(project: first, defaults: defaults), ["/one/report.html", "https://claude.ai/artifacts/abc"])
        XCTAssertEqual(ArtifactHistory.load(project: second, defaults: defaults), ["/two/report.html"])
        ArtifactHistory.remove("/one/report.html", project: first, defaults: defaults)
        XCTAssertEqual(ArtifactHistory.load(project: first, defaults: defaults), ["https://claude.ai/artifacts/abc"])
        XCTAssertEqual(ArtifactHistory.title("/one/report.html"), "report.html")
        XCTAssertEqual(ArtifactHistory.title("https://claude.ai/artifacts/abc"), "abc")
    }
}
