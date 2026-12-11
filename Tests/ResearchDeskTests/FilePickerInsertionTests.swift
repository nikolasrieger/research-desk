import XCTest
@testable import ResearchDesk

final class FilePickerInsertionTests: XCTestCase {
    func testImageInsertionPreservesTextOnBothSidesOfUnicodeCursor() {
        let source = "🦔 BeforeAfter"
        let edit = NoteImageInsertion(offset: ("🦔 Before" as NSString).length, markdown: "![plot](file:///plot.png)").edit(in: source)
        XCTAssertEqual((source as NSString).replacingCharacters(in: edit.range, with: edit.text), "🦔 Before\n\n![plot](file:///plot.png)\n\nAfter")
        XCTAssertEqual(edit.range.length, 0)
    }
    func testImageInsertionAtEndAndEmptyNote() {
        let image = "![plot](file:///plot.png)"
        let empty = NoteImageInsertion(offset: 0, markdown: image).edit(in: "")
        XCTAssertEqual(empty.text, image + "\n\n")
        let source = "Existing note\n\n"
        let edit = NoteImageInsertion(offset: Int.max, markdown: image).edit(in: source)
        XCTAssertEqual((source as NSString).replacingCharacters(in: edit.range, with: edit.text), source + image + "\n\n")
    }
    func testPastedPathsSupportQuotesFileURLsAndRelativeFolders() {
        XCTAssertEqual(PickerLocation.path("  '/tmp/my plots'\n", relativeTo: "/"), "/tmp/my plots")
        XCTAssertEqual(PickerLocation.path("file:///tmp/my%20plots", relativeTo: "/"), "/tmp/my plots")
        XCTAssertEqual(PickerLocation.path("../plots", relativeTo: "/tmp/project"), "/tmp/plots")
        XCTAssertEqual(PickerLocation.path("~/plots", relativeTo: "/tmp"), "~/plots")
    }
    func testLocalListingReportsInvalidPathAndIncludesFolders() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("plots"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data().write(to: root.appendingPathComponent("notes.md"))
        let result = PickerLocation.list(host: "", path: root.path)
        let listing = try XCTUnwrap(result.0)
        XCTAssertEqual(listing.entries.map(\.name), ["plots", "notes.md"])
        XCTAssertTrue(listing.entries[0].directory)
        XCTAssertFalse(listing.entries[1].directory)
        let missing = PickerLocation.list(host: "", path: root.appendingPathComponent("missing").path)
        XCTAssertNil(missing.0)
        XCTAssertFalse(missing.1.isEmpty)
    }
}
