import XCTest
import AppKit
@testable import ResearchDesk

final class NotesTests: XCTestCase {
    func testCommentAnchorsFollowUnicodeInsertionAndDetachWhenEdited() {
        let comment = NoteComment(quote: "tea", location: 3, length: 3)
        let moved = NoteComment.rebase([comment], from: "🦔 tea", to: "Hello 🦔 tea")[0]
        XCTAssertEqual(moved.location, 9)
        let detached = NoteComment.rebase([moved], from: "Hello 🦔 tea", to: "Hello 🦔 coffee")[0]
        XCTAssertNil(detached.location)
        XCTAssertEqual(detached.quote, "tea")
        XCTAssertEqual(detached.id, comment.id)
    }

    @MainActor
    func testCommentsPersistIndependentlyPerProject() throws {
        let domain = "ResearchDesk.CommentsTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let model = DeskModel(defaults: defaults, loadWorkspace: false)
        let first = Project(name: "First", path: "/tmp/first")
        let second = Project(name: "Second", path: "/tmp/second")
        model.setNote("passage", for: first)
        var comment = NoteComment(quote: "passage", location: 0, length: 7)
        comment.body = "Check this claim"
        model.note(for: first).comments = [comment]
        model.saveNoteComments(for: first)
        let reopened = DeskModel(defaults: defaults, loadWorkspace: false)
        XCTAssertEqual(reopened.note(for: first).comments, [comment])
        XCTAssertTrue(reopened.note(for: second).comments.isEmpty)
    }

    @MainActor
    func testPendingNotesFlushLatestEditsAcrossProjects() throws {
        let domain = "ResearchDesk.NotesTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let model = DeskModel(defaults: defaults, loadWorkspace: false)
        let first = Project(name: "First", path: "/tmp/first")
        let second = Project(name: "Second", path: "/tmp/second")
        model.setNote("draft", for: first)
        model.setNote("latest", for: first)
        model.setNote("other project", for: second)
        XCTAssertNil(defaults.data(forKey: "projectNotes"))
        model.flushNotes()
        let data = try XCTUnwrap(defaults.data(forKey: "projectNotes"))
        let saved = try JSONDecoder().decode([UUID: String].self, from: data)
        XCTAssertEqual(saved, [first.id: "latest", second.id: "other project"])
    }

    func testImportedImageSurvivesSourceRemovalAndMarkdownRoundTrips() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("plot [final].png")
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: source)
        let project = Project(name: "Notes", path: root.path)
        let imported = try NoteAttachments.importImage(project: project, path: source.path, root: root.appendingPathComponent("attachments"))
        try FileManager.default.removeItem(at: source)
        XCTAssertTrue(FileManager.default.fileExists(atPath: imported.path))
        let parsed = try XCTUnwrap(NoteImageLink.parse(NoteAttachments.markdown(url: imported, name: "plot [final].png")))
        XCTAssertEqual(parsed.url, imported)
        XCTAssertEqual(parsed.alt, "plot final.png")
    }
    func testInvalidImageDoesNotLeaveAnAttachment() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("fake.png")
        try Data("Not an image".utf8).write(to: source)
        let project = Project(name: "Notes", path: root.path)
        let attachments = root.appendingPathComponent("attachments")
        XCTAssertThrowsError(try NoteAttachments.importImage(project: project, path: source.path, root: attachments))
        let files = try FileManager.default.contentsOfDirectory(atPath: attachments.appendingPathComponent(project.id.uuidString).path)
        XCTAssertTrue(files.isEmpty)
    }
    func testSearchRangesSupportCaseAndUnicode() {
        let text = "🦔 Tea, tea and TEA"
        let ranges = NoteSearch.ranges(in: text, query: "tea")
        XCTAssertEqual(ranges.count, 3)
        XCTAssertEqual(ranges.map { (text as NSString).substring(with: $0) }, ["Tea", "tea", "TEA"])
        XCTAssertTrue(NoteSearch.ranges(in: text, query: "").isEmpty)
    }
    func testImageParserDoesNotTreatCodeOrRemoteURLsAsLocalImages() {
        XCTAssertNil(NoteImageLink.parse("![plot](https://example.com/image.png)"))
        XCTAssertNil(NoteImageLink.parse("`![plot](file:///tmp/image.png)`"))
    }
}
