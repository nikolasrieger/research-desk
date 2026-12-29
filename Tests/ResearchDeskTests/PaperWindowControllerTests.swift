import XCTest
import AppKit
import SwiftUI
import CoreImage
@testable import ResearchDesk

@MainActor final class PaperWindowControllerTests: XCTestCase {
    private struct PopupContent: View {
        var body: some View {
            VStack { Text("Popup content"); Color.white.frame(height: 100) }
                .frame(width: 240, height: 180)
        }
    }
    private func makeWindow(width: CGFloat = 600, height: CGFloat = 450) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: width, height: height),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        return window
    }
    private func paperFilters(_ window: NSWindow) -> [CIFilter] {
        window.contentView?.contentFilters.filter { $0.name == PaperWindowController.filterName } ?? []
    }
    private func textures(_ window: NSWindow) -> [NSView] {
        window.contentView?.superview?.subviews.filter { $0.identifier == PaperWindowController.textureIdentifier } ?? []
    }
    private func waitForPaper(_ window: NSWindow) async throws {
        let deadline = Date().addingTimeInterval(3)
        while paperFilters(window).isEmpty && Date() < deadline {
            NSApplication.shared.updateWindows()
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTAssertEqual(paperFilters(window).count, 1)
    }
    private func close(_ owner: NSWindow) {
        for sheet in owner.sheets { owner.endSheet(sheet); sheet.orderOut(nil); sheet.close() }
        owner.orderOut(nil)
        owner.close()
    }

    func testSheetsWithoutPaperModifierReceiveLiveStyleAndRestoreCleanly() async throws {
        let owner = makeWindow(), sheet = makeWindow(width: 520, height: 360)
        let originalAppearance = sheet.appearance
        let originalBackground = sheet.backgroundColor
        let root = try XCTUnwrap(sheet.contentView)
        root.wantsLayer = true
        let foreign = try XCTUnwrap(CIFilter(name: "CIColorControls"))
        foreign.name = "ExistingEffect"
        root.contentFilters = [foreign]
        let controller = PaperWindowController(windows: { [owner] })
        defer { controller.stop(); close(owner) }
        owner.orderFront(nil)
        controller.configure(enabled: true, tone: PaperTone(), grain: 0.35)
        owner.beginSheet(sheet, completionHandler: nil)
        try await waitForPaper(sheet)
        XCTAssertEqual(sheet.appearance?.name, .aqua)
        XCTAssertTrue(root.contentFilters.contains { $0.name == "ExistingEffect" })
        XCTAssertEqual(textures(sheet).count, 1, "One texture overlay per window")
        for _ in 0..<4 { controller.refresh() }
        XCTAssertEqual(paperFilters(sheet).count, 1)
        XCTAssertEqual(textures(sheet).count, 1)
        controller.configure(enabled: true, tone: PaperTone(warmth: 1), grain: 0.35)
        let red = try XCTUnwrap(paperFilters(sheet).first)
        let green = try XCTUnwrap(red.value(forKey: "inputGVector") as? CIVector)
        let blue = try XCTUnwrap(red.value(forKey: "inputBVector") as? CIVector)
        for index in 0..<4 { XCTAssertEqual(green.value(at: index), 0); XCTAssertEqual(blue.value(at: index), 0) }
        let texture = try XCTUnwrap(textures(sheet).first)
        XCTAssertTrue(texture.superview === root.superview)
        let textureFilter = try XCTUnwrap(texture.contentFilters.first)
        let textureBlue = try XCTUnwrap(textureFilter.value(forKey: "inputBVector") as? CIVector)
        let textureGreen = try XCTUnwrap(textureFilter.value(forKey: "inputGVector") as? CIVector)
        for index in 0..<4 { XCTAssertEqual(textureBlue.value(at: index), 0); XCTAssertEqual(textureGreen.value(at: index), 0) }
        controller.configure(enabled: true, tone: PaperTone(warmth: 1), grain: 0)
        XCTAssertTrue(textures(sheet).isEmpty, "Texture zero removes the overlay immediately")
        controller.configure(enabled: false, tone: PaperTone(), grain: 0.35)
        XCTAssertTrue(paperFilters(sheet).isEmpty)
        XCTAssertEqual(root.contentFilters.map(\.name), ["ExistingEffect"])
        XCTAssertEqual(sheet.appearance?.name, .darkAqua)
        controller.stop()
        XCTAssertEqual(sheet.appearance?.name, originalAppearance?.name)
        XCTAssertEqual(sheet.backgroundColor, originalBackground)
    }

    func testNestedPopoversAreDiscoveredAndRestyledWhenReopened() async throws {
        let owner = makeWindow()
        let controller = PaperWindowController(windows: { [owner] })
        let first = NSPopover(), second = NSPopover()
        for popover in [first, second] {
            let content = NSHostingController(rootView: PopupContent())
            popover.contentViewController = content
            popover.contentSize = NSSize(width: 240, height: 180)
            popover.behavior = .applicationDefined
            popover.animates = false
        }
        defer { second.close(); first.close(); controller.stop(); close(owner) }
        owner.orderFront(nil)
        controller.configure(enabled: true, tone: PaperTone(warmth: 0.6), grain: 0.35)
        let anchor = try XCTUnwrap(owner.contentView)
        first.show(relativeTo: NSRect(x: 30, y: 30, width: 20, height: 20), of: anchor, preferredEdge: .maxX)
        let firstContent = try XCTUnwrap(first.contentViewController?.view)
        let firstWindow = try XCTUnwrap(firstContent.window)
        try await waitForPaper(firstWindow)
        second.show(relativeTo: NSRect(x: 20, y: 20, width: 20, height: 20), of: firstContent, preferredEdge: .maxX)
        let secondWindow = try XCTUnwrap(second.contentViewController?.view.window)
        try await waitForPaper(secondWindow)
        controller.configure(enabled: false, tone: PaperTone(), grain: 0)
        XCTAssertTrue(paperFilters(firstWindow).isEmpty)
        XCTAssertTrue(paperFilters(secondWindow).isEmpty)
        second.close(); first.close()
        NSApplication.shared.updateWindows()
        try await Task.sleep(for: .milliseconds(30))
        controller.configure(enabled: true, tone: PaperTone(), grain: 0.35)
        first.show(relativeTo: NSRect(x: 30, y: 30, width: 20, height: 20), of: anchor, preferredEdge: .maxX)
        try await waitForPaper(try XCTUnwrap(first.contentViewController?.view.window))
    }

    func testLateHostingViewAndResetLayerAreRepairedWithoutASettingsChange() async throws {
        let owner = makeWindow()
        let controller = PaperWindowController(windows: { [owner] })
        defer { controller.stop(); close(owner) }
        owner.orderFront(nil)
        controller.configure(enabled: true, tone: PaperTone(), grain: 0.35)
        let originalRoot = try XCTUnwrap(owner.contentView)
        let replacement = NSView(frame: originalRoot.bounds)
        owner.contentView = replacement
        try await waitForPaper(owner)
        XCTAssertFalse(originalRoot.contentFilters.contains { $0.name == PaperWindowController.filterName })
        replacement.contentFilters = []
        try await waitForPaper(owner)
        XCTAssertEqual(paperFilters(owner).count, 1)
        XCTAssertEqual(textures(owner).count, 1)
        let texture = try XCTUnwrap(textures(owner).first)
        texture.contentFilters = []
        controller.refresh()
        XCTAssertEqual(texture.contentFilters.map(\.name), [PaperWindowController.filterName])
    }
}
