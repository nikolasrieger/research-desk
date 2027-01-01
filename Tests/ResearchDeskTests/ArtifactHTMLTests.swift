import XCTest
@testable import ResearchDesk

final class ArtifactHTMLTests: XCTestCase {
    func testReferencedMediaAndStylesAreCollectedWithinProject() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("reports"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = [
            "reports/index.html": "<img src='../plot%20one.png'><video poster='../poster.jpg'><source src='../movie.mp4'></video><link href='../style.css'><img src='https://example.com/no.png'><img src='../../outside.png'>",
            "style.css": "body { background: url('background.png') }",
            "plot one.png": "image", "poster.jpg": "poster", "movie.mp4": "video", "background.png": "image", "unrelated.bin": "skip"
        ]
        for (name, text) in files { try text.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", "-c", ArtifactHTML.assetScript, root.path, root.appendingPathComponent("reports/index.html").path]
        let pipe = Pipe(); process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        let paths = try JSONDecoder().decode([String].self, from: data)
        XCTAssertEqual(Set(paths), Set(files.keys.filter { $0 != "unrelated.bin" }))
        let archiveURL = root.appendingPathComponent("bundle.tar")
        FileManager.default.createFile(atPath: archiveURL.path, contents: nil)
        let archive = try FileHandle(forWritingTo: archiveURL)
        let export = Process()
        export.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        export.arguments = process.arguments! + ["archive"]
        export.standardOutput = archive
        try export.run(); export.waitUntilExit(); try archive.close()
        XCTAssertEqual(export.terminationStatus, 0)
        let extracted = root.appendingPathComponent("extracted")
        try FileManager.default.createDirectory(at: extracted, withIntermediateDirectories: true)
        let (_, failure, code) = Command.run("/usr/bin/tar", ["-xf", archiveURL.path, "-C", extracted.path])
        XCTAssertEqual(code, 0, failure)
        for path in paths {
            XCTAssertEqual(try Data(contentsOf: extracted.appendingPathComponent(path)), try Data(contentsOf: root.appendingPathComponent(path)))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: extracted.appendingPathComponent("unrelated.bin").path))

    }
}

extension ArtifactHTMLTests {
    func testBrowserHTMLLoadsPageAssetsWithoutPreloadingLinkedDocuments() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = ["index.html": "<link href='style.css'><img src='plot.png'><a href='other.html'>Other report</a><a href='data.csv'>Data</a>",
                     "style.css": "body{}", "plot.png": "image", "other.html": "<img src='unrelated.png'>", "data.csv": "data", "unrelated.png": "unused"]
        for (name, value) in files { try value.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        let archive = root.appendingPathComponent("assets.tar")
        FileManager.default.createFile(atPath: archive.path, contents: nil)
        let handle = try FileHandle(forWritingTo: archive)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", "-c", ArtifactHTML.assetScript, root.path, root.appendingPathComponent("index.html").path, "archive-assets"]
        process.standardOutput = handle
        try process.run(); process.waitUntilExit(); try handle.close()
        XCTAssertEqual(process.terminationStatus, 0)
        let result = Command.run("/usr/bin/tar", ["-tf", archive.path])
        XCTAssertEqual(result.2, 0, result.1)
        XCTAssertEqual(Set(result.0.split(separator: "\n").map(String.init)), ["index.html", "style.css", "plot.png"])
        let snapshot = ArtifactHTMLFile(root: root.appendingPathComponent("snapshot"), url: root.appendingPathComponent("snapshot/index.html"), originalRoot: "/remote/workspace")
        XCTAssertEqual(snapshot.originalURL(for: snapshot.root.appendingPathComponent("other.html"))?.path, "/remote/workspace/other.html")
        XCTAssertNil(snapshot.originalURL(for: URL(fileURLWithPath: "/outside/report.html")))
    }
}
