import XCTest
import SwiftUI
import AppKit
@testable import ResearchDesk

final class SettingsSheetTests: XCTestCase {
    @MainActor
    private final class ContentState: ObservableObject {
        @Published var expanded = false
    }

    private struct Fixture: View {
        @ObservedObject var state: ContentState
        var body: some View {
            VStack(spacing: 0) {
                Color.clear.frame(height: 80)
                DeskSettingsContent(maximumHeight: 400) {
                    VStack(spacing: 0) {
                        DeskSettingsContent(maximumHeight: 100) {
                            Color.clear.frame(height: 900)
                        }
                        if state.expanded { Color.clear.frame(height: 180) }
                    }
                }
            }.deskSettingsSheet()
        }
    }

    @MainActor
    func testNestedScrollingContentFitsAndExpansionGrowsThenShrinks() async {
        let state = ContentState()
        let hosting = NSHostingView(rootView: Fixture(state: state))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        defer { window.close() }
        await settle(hosting)
        let collapsed = hosting.fittingSize.height
        XCTAssertEqual(collapsed, 180, accuracy: 2)
        state.expanded = true
        await settle(hosting)
        XCTAssertEqual(hosting.fittingSize.height, 360, accuracy: 2)
        state.expanded = false
        await settle(hosting)
        XCTAssertEqual(hosting.fittingSize.height, collapsed, accuracy: 2)
    }

    @MainActor
    private func settle(_ hosting: NSView) async {
        for _ in 0..<8 {
            hosting.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(25))
        }
    }
}
