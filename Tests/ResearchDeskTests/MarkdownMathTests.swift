import XCTest
@testable import ResearchDesk

final class MarkdownMathTests: XCTestCase {
    func testSingleLineAndMultilineDisplayMath() throws {
        let single = try XCTUnwrap(MarkdownMathParser.parse([#"$$\frac{1}{2}$$"#], at: 0))
        XCTAssertEqual(single.source, #"\frac{1}{2}"#)
        XCTAssertEqual(single.consumed, 1)
        let multiline = try XCTUnwrap(MarkdownMathParser.parse(["$$", #"x^2 + y^2"#, "= z^2", "$$", "after"], at: 0))
        XCTAssertEqual(multiline.source, "x^2 + y^2\n= z^2\n")
        XCTAssertEqual(multiline.consumed, 4)
    }
    func testIncompleteOrInlineDelimitersRemainText() {
        XCTAssertNil(MarkdownMathParser.parse(["$$", "x + y"], at: 0))
        XCTAssertNil(MarkdownMathParser.parse(["Text $$x$$"], at: 0))
        XCTAssertNil(MarkdownMathParser.parse(["$$x$$ and more"], at: 0))
        XCTAssertNil(MarkdownMathParser.parse(["ordinary"], at: 0))
    }
}
