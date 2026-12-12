import AppKit
import XCTest
@testable import ResearchDesk

final class ProjectMenuTests: XCTestCase {
    @MainActor
    func testOpenMenuKeepsOriginalProjectActionsWhenRowUpdates() throws {
        _ = NSApplication.shared
        let view = ProjectRowDrag.DragView(frame: .zero)
        var selected = ""
        view.menuItems = [.init(title: "Rename…", action: { selected = "original" }), .separator]
        let menu = try XCTUnwrap(view.menu(for: NSEvent()))
        view.menuItems = [.init(title: "Rename…", action: { selected = "updated" })]
        XCTAssertFalse(menu.autoenablesItems)
        XCTAssertTrue(menu.items[1].isSeparatorItem)
        XCTAssertEqual(selected, "")
        menu.performActionForItem(at: 0)
        XCTAssertEqual(selected, "original")
        let next = try XCTUnwrap(view.menu(for: NSEvent()))
        next.performActionForItem(at: 0)
        XCTAssertEqual(selected, "updated")
    }
}
