import XCTest
@testable import ResearchDesk

final class SidebarSizingTests: XCTestCase {
    @MainActor
    func testResizedWidthPersistsWithoutSavingEveryDragUpdate() throws {
        let domain = "ResearchDesk.SidebarSizingTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let sizing = SidebarSizing(defaults: defaults)
        XCTAssertEqual(sizing.width, 224)
        sizing.resize(to: 267)
        XCTAssertNil(defaults.object(forKey: "sidebarWidth"))
        sizing.save()
        XCTAssertEqual(SidebarSizing(defaults: defaults).width, 267)
        sizing.resize(to: 213)
        sizing.save()
        XCTAssertEqual(SidebarSizing(defaults: defaults).width, 213)
    }

    @MainActor
    func testWidthIsBoundedAndInvalidUpdatesAreIgnored() throws {
        let domain = "ResearchDesk.SidebarSizingTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set(999, forKey: "sidebarWidth")
        let sizing = SidebarSizing(defaults: defaults)
        XCTAssertEqual(sizing.width, 360)
        sizing.resize(to: -40)
        XCTAssertEqual(sizing.width, 200)
        sizing.resize(to: .infinity)
        sizing.resize(to: .nan)
        XCTAssertEqual(sizing.width, 200)
        sizing.save()
        XCTAssertEqual(SidebarSizing(defaults: defaults).width, 200)
    }
}
