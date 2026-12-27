import XCTest
@testable import ResearchDesk

final class ResearchProjectSetupTests: XCTestCase {
    func testCreatesEmptyFolderAndRefusesExistingFolder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = try ResearchProjectSetup.create(folder: "idea with spaces", parent: root.path, host: "")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: path), [])
        XCTAssertThrowsError(try ResearchProjectSetup.create(folder: "idea with spaces", parent: root.path, host: ""))
    }
    func testExistingIdeasDecodeWithoutChecklistFields() throws {
        let data = Data(#"[{"id":"C1000000-0000-0000-0000-000000000001","title":"Idea","note":"Notes","host":"","parent":"/tmp","folder":"idea"}]"#.utf8)
        var ideas = try JSONDecoder().decode([ResearchIdea].self, from: data)
        XCTAssertEqual(ideas.first?.note, "Notes")
        XCTAssertNil(ideas.first?.completed)
        ideas[0].completed = true
        ideas[0].projectID = UUID()
        let restored = try JSONDecoder().decode([ResearchIdea].self, from: JSONEncoder().encode(ideas))
        XCTAssertEqual(restored[0].completed, true)
        XCTAssertEqual(restored[0].projectID, ideas[0].projectID)
    }
    func testMultilineIdeaTitleMovesDetailsIntoNotesWithoutLosingExistingNotes() {
        var idea = ResearchIdea(title: "A short title\nFirst detail\nSecond detail", note: "Earlier notes")
        idea.separateTitleAndNotes()
        XCTAssertEqual(idea.title, "A short title")
        XCTAssertEqual(idea.note, "First detail\nSecond detail\n\nEarlier notes")
        idea.separateTitleAndNotes()
        XCTAssertEqual(idea.note, "First detail\nSecond detail\n\nEarlier notes")
    }
    func testRejectsTraversalAndRelativeParent() {
        for folder in ["", ".", "..", "../escape", "a/b"] {
            XCTAssertThrowsError(try ResearchProjectSetup.validate(folder: folder, parent: "/tmp"))
        }
        XCTAssertThrowsError(try ResearchProjectSetup.validate(folder: "idea", parent: "relative"))
    }
}

extension ResearchProjectSetupTests {
    func testCompletedIdeasFollowActiveIdeasWithoutChangingGroupOrder() throws {
        let first = ResearchIdea(title: "Completed first", completed: true)
        let legacy = ResearchIdea(title: "Legacy active")
        let second = ResearchIdea(title: "Completed second", completed: true)
        var active = ResearchIdea(title: "Active", completed: false)
        let ideas = [first, legacy, second, active]
        XCTAssertEqual(ResearchIdea.ordered(ideas, showCompleted: true).map(\.id), [legacy.id, active.id, first.id, second.id])
        XCTAssertEqual(ideas.map(\.id), [first.id, legacy.id, second.id, active.id])
        active.completed = true
        XCTAssertEqual(ResearchIdea.ordered([first, legacy, second, active], showCompleted: true).map(\.id), [legacy.id, first.id, second.id, active.id])
    }

    func testHidingAndShowingCompletedIdeasPreservesTheirContentsAndProjectLinks() throws {
        let projectID = UUID()
        let done = ResearchIdea(title: "Done", note: "Keep these notes", completed: true, projectID: projectID)
        let active = ResearchIdea(title: "Next")
        let ideas = [done, active]
        XCTAssertEqual(ResearchIdea.ordered(ideas, showCompleted: false).map(\.id), [active.id])
        let restored = try JSONDecoder().decode([ResearchIdea].self, from: JSONEncoder().encode(ideas))
        let visible = ResearchIdea.ordered(restored, showCompleted: true)
        XCTAssertEqual(visible.map(\.id), [active.id, done.id])
        XCTAssertEqual(visible.last?.note, "Keep these notes")
        XCTAssertEqual(visible.last?.projectID, projectID)
        XCTAssertTrue(ResearchIdea.ordered([done], showCompleted: false).isEmpty)
    }
}
