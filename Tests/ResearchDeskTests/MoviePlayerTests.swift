import XCTest
import SwiftUI
import AppKit
import AVKit
@testable import ResearchDesk

final class MoviePlayerTests: XCTestCase {
    @MainActor private final class FixtureState: ObservableObject {
        @Published var media: MediaPreviewFile?
    }

    private struct Fixture: View {
        @ObservedObject var state: FixtureState
        var body: some View {
            Group {
                if let media = state.media { DeskMoviePlayer(media: media) }
                else { Color.clear }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @MainActor
    func testNativeMovieViewMountsReplacesAndReleasesMedia() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try fixtureMovie(in: root, name: "first")
        let second = try fixtureMovie(in: root, name: "second")
        let state = FixtureState()
        state.media = try MediaPreviewFile.load(project: Project(name: "Movie", path: root.path), path: first.path)
        let firstCopy = try XCTUnwrap(state.media?.url)
        let hosting = NSHostingView(rootView: Fixture(state: state))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 650), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        defer { window.close() }
        try await settle(hosting)
        let view = try XCTUnwrap(findPlayer(in: hosting))
        XCTAssertEqual(view.controlsStyle, .inline)
        XCTAssertTrue(view.showsFullScreenToggleButton)
        XCTAssertNotNil(view.player?.currentItem)
        XCTAssertEqual((view.player?.currentItem?.asset as? AVURLAsset)?.url, firstCopy)
        view.player?.play()
        try await Task.sleep(for: .milliseconds(150))

        state.media = try MediaPreviewFile.load(project: Project(name: "Movie", path: root.path), path: second.path)
        let secondCopy = try XCTUnwrap(state.media?.url)
        try await settle(hosting)
        XCTAssertEqual((view.player?.currentItem?.asset as? AVURLAsset)?.url, secondCopy)
        XCTAssertFalse(FileManager.default.fileExists(atPath: firstCopy.path))

        state.media = nil
        try await settle(hosting)
        XCTAssertNil(view.player)
        XCTAssertFalse(FileManager.default.fileExists(atPath: secondCopy.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.path))
    }

    @MainActor
    func testEmbeddedAndExpandedMP4PreviewsMountNativePlayer() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try fixtureMovie(in: root, name: "preview")
        let project = Project(name: "Movie", path: root.path)
        for standalone in [false, true] {
            let content: AnyView
            if standalone { content = AnyView(DeskPreviewPopup(request: PreviewWindowRequest(project: project, path: source.path), size: CGSize(width: 860, height: 610))) }
            else { content = AnyView(AgentFilePreviewContent(project: project, path: source.path, openLink: { _ in .systemAction }, allowsNewWindow: false)) }
            let hosting = NSHostingView(rootView: content)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 650), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = hosting
            let deadline = Date().addingTimeInterval(10)
            while findPlayer(in: hosting) == nil && Date() < deadline {
                hosting.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(50))
            }
            try await settle(hosting)
            let player = try XCTUnwrap(findPlayer(in: hosting), "MP4 must mount a native view in the complete preview")
            XCTAssertNotNil(player.player?.currentItem)
            XCTAssertGreaterThan(player.frame.width, 600)
            XCTAssertGreaterThan(player.frame.height, 400)
            window.contentView = nil
            window.close()
        }
    }

    private func fixtureMovie(in root: URL, name: String) throws -> URL {
        let ffmpeg = "/opt/homebrew/bin/ffmpeg"
        guard FileManager.default.isExecutableFile(atPath: ffmpeg) else { throw XCTSkip("FFmpeg is needed to generate the silent test clip.") }
        let url = root.appendingPathComponent(name + ".mp4")
        let (_, error, status) = Command.run(ffmpeg, ["-v", "error", "-f", "lavfi", "-i", "color=c=black:s=64x64:r=10:d=0.5", "-c:v", "libx264", "-pix_fmt", "yuv420p", "-an", url.path], timeout: 15)
        XCTAssertEqual(status, 0, error)
        return url
    }

    @MainActor private func settle(_ view: NSView) async throws {
        for _ in 0..<8 { view.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(50)) }
    }

    @MainActor private func findPlayer(in view: NSView) -> AVPlayerView? {
        if let player = view as? AVPlayerView { return player }
        for child in view.subviews { if let player = findPlayer(in: child) { return player } }
        return nil
    }
}
