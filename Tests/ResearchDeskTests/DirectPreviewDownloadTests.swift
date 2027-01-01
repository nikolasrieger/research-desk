import XCTest
@testable import ResearchDesk

final class DirectPreviewDownloadTests: XCTestCase {
    @MainActor
    func testDownloadIsIndependentOfPreviewSizeLimitsAndPreservesExistingDownloads() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let workspace = root.appendingPathComponent("workspace")
        let downloads = root.appendingPathComponent("Downloads")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        let source = workspace.appendingPathComponent("large figure.pdf")
        let bytes = Data(repeating: 0x7f, count: 15_000_001)
        try bytes.write(to: source)
        let existing = downloads.appendingPathComponent(source.lastPathComponent)
        try Data("Keep the existing download".utf8).write(to: existing)
        // No preview or resolver is started: downloading works before either has completed.
        let state = FileDownloadState()
        await state.download(project: Project(name: "Preview", path: workspace.path), path: source.path, directory: downloads)
        XCTAssertFalse(state.downloading)
        XCTAssertTrue(state.error.isEmpty, state.error)
        let destination = try XCTUnwrap(state.downloadedURL)
        XCTAssertEqual(destination.lastPathComponent, "large figure (1).pdf")
        XCTAssertEqual(try Data(contentsOf: destination), bytes)
        XCTAssertEqual(try String(contentsOf: existing, encoding: .utf8), "Keep the existing download")
    }

    @MainActor
    func testDirectLinkDownloadScopesOutsideWorkspaceAndCanRetryAfterFailure() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let downloads = root.appendingPathComponent("Downloads")
        let file = root.appendingPathComponent("linked file.txt")
        let project = Project(name: "Workspace", path: root.appendingPathComponent("workspace").path)
        let state = FileDownloadState()
        await state.download(project: project, path: file.path, directory: downloads)
        XCTAssertFalse(state.downloading)
        XCTAssertFalse(state.error.isEmpty)
        XCTAssertNil(state.downloadedURL)
        try "Full linked file contents 🌙".write(to: file, atomically: true, encoding: .utf8)
        await state.download(project: project, path: file.path, directory: downloads)
        XCTAssertTrue(state.error.isEmpty, state.error)
        XCTAssertEqual(try String(contentsOf: XCTUnwrap(state.downloadedURL), encoding: .utf8), "Full linked file contents 🌙")
    }
}
