import XCTest
@testable import ResearchDesk

final class AppendResponseToNotesTests: XCTestCase {
    @MainActor
    func testAppendsWholeResponsePreservingExactExistingTextAndComments() throws {
        let domain = "ResearchDesk.AppendNotes." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let project = Project(name: "Research", path: "/tmp/research")
        let model = DeskModel(defaults: defaults, loadWorkspace: false)
        let existing = "# My notes\n\n🦔 Keep this text.  \n\n```tex\n\\cite{existing}\n```\n  "
        model.setNote(existing, for: project)
        var comment = NoteComment(quote: "Keep this text.", location: (existing as NSString).range(of: "Keep this text.").location, length: 15)
        comment.body = "Keep this comment too"
        model.note(for: project).comments = [comment]
        let response = "  # Complete response\n\n| A | B |\n|---|---|\n| 1 | 2 |\n\n```swift\nlet value = 42\n```\n\n" + String(repeating: "Full response content 🌙\n", count: 10_000) + "\nFinal sentence.  \n"
        model.appendToNotes(response, for: project)
        let actual = model.note(for: project).text
        XCTAssertEqual(actual, existing + "\n\n" + response)
        XCTAssertTrue(actual.hasPrefix(existing))
        XCTAssertTrue(actual.hasSuffix(response))
        XCTAssertEqual(model.note(for: project).comments, [comment])
        // The append is persisted immediately, even before the normal editor debounce fires.
        let reopened = DeskModel(defaults: defaults, loadWorkspace: false)
        let saved = try JSONDecoder().decode([UUID: String].self, from: XCTUnwrap(defaults.data(forKey: "projectNotes")))
        XCTAssertEqual(saved[project.id], actual)
        XCTAssertEqual(reopened.note(for: project).comments, [comment])
    }

    @MainActor
    func testReadsLatestDraftAndConsecutiveAppendsKeepOrderAndProjectIsolation() throws {
        let domain = "ResearchDesk.AppendNotesLatest." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let first = Project(name: "First", path: "/tmp/first")
        let second = Project(name: "Second", path: "/tmp/second")
        let model = DeskModel(defaults: defaults, loadWorkspace: false)
        model.setNote("Old text", for: first)
        model.setNote("Other project's notes", for: second)
        model.setNote("Latest unsaved edits\n", for: first)
        model.appendToNotes("First response", for: first)
        model.setNote(model.note(for: first).text + "\nMy new edits", for: first)
        model.appendToNotes("Second response", for: first)
        XCTAssertEqual(model.note(for: first).text, "Latest unsaved edits\n\nFirst response\nMy new edits\n\nSecond response")
        XCTAssertEqual(model.note(for: second).text, "Other project's notes")
        XCTAssertNil(model.selected, "Appending must not navigate away from the conversation")
        let saved = try JSONDecoder().decode([UUID: String].self, from: XCTUnwrap(defaults.data(forKey: "projectNotes")))
        XCTAssertEqual(saved[first.id], model.note(for: first).text)
        XCTAssertEqual(saved[second.id], "Other project's notes")
    }

    @MainActor
    func testEmptyAndWhitespaceResponsesDoNotChangeNotesAndSeparatorsDoNotTrimThem() throws {
        let domain = "ResearchDesk.AppendNotesWhitespace." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let model = DeskModel(defaults: defaults, loadWorkspace: false)
        for original in ["", "existing", "existing\n", "existing\n\n", "existing\n\n\n", "   "] {
            let project = Project(name: "Notes", path: "/tmp/" + UUID().uuidString)
            model.setNote(original, for: project)
            model.appendToNotes("", for: project)
            model.appendToNotes(" \n\t ", for: project)
            XCTAssertEqual(model.note(for: project).text, original)
            model.appendToNotes("Response\n", for: project)
            let separator = original.isEmpty || original.hasSuffix("\n\n") ? "" : original.hasSuffix("\n") ? "\n" : "\n\n"
            XCTAssertEqual(model.note(for: project).text, original + separator + "Response\n")
        }
    }
}
