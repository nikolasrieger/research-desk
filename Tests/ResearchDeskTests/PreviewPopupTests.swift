import XCTest
import SwiftUI
import AppKit
@testable import ResearchDesk

final class PreviewPopupTests: XCTestCase {
    private struct OpenOnAppear: View {
        let request: PreviewWindowRequest
        @Environment(\.deskOpenPreview) private var openPreview
        var body: some View {
            Color.clear.onAppear { openPreview(request) }
        }
    }

    @MainActor func testExpandedPreviewIsAttachedAndNearlyFillsItsDesk() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("preview.txt")
        try "A preview in the same research desk.".write(to: file, atomically: true, encoding: .utf8)
        let request = PreviewWindowRequest(project: Project(name: "Preview fixture", path: directory.path), path: file.path)
        let hosting = NSHostingView(rootView: OpenOnAppear(request: request).deskPreviewPopups())
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 650),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        defer {
            for sheet in window.sheets { window.endSheet(sheet); sheet.orderOut(nil) }
            window.contentView = nil
            window.close()
            try? FileManager.default.removeItem(at: directory)
        }
        window.orderFront(nil)
        let deadline = Date().addingTimeInterval(5)
        while window.sheets.isEmpty && Date() < deadline {
            hosting.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
        }
        let sheet = try XCTUnwrap(window.sheets.first, "Expanded previews must attach to their desk")
        // Allow the native sheet's opening animation to settle before measuring.
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(window.sheets.count, 1)
        XCTAssertTrue(sheet.sheetParent === window)
        XCTAssertGreaterThan(sheet.frame.width, hosting.bounds.width * 0.9)
        XCTAssertGreaterThan(sheet.frame.height, hosting.bounds.height * 0.85)
        XCTAssertLessThan(sheet.frame.width, window.frame.width)
        XCTAssertLessThan(sheet.frame.height, window.frame.height)
    }
}
