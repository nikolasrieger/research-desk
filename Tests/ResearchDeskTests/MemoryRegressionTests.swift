import XCTest
import AppKit
import Darwin
@testable import ResearchDesk

final class MemoryRegressionTests: XCTestCase {
    func testProducerWaitsWhenQueueIsFullAndDeliversEveryEvent() async {
        let stream = BoundedEventStream<Int>(maximumBytes: 100, maximumCount: 2)
        let thirdProduced = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            stream.yield(0, bytes: 40)
            stream.yield(1, bytes: 40)
            stream.yield(2, bytes: 40)
            thirdProduced.signal()
            for value in 3..<1000 { stream.yield(value, bytes: 40) }
            stream.finish(with: 1000)
        }
        XCTAssertEqual(thirdProduced.wait(timeout: .now() + 0.1), .timedOut)
        var expected = 0
        for await value in stream {
            XCTAssertEqual(value, expected)
            expected += 1
        }
        XCTAssertEqual(expected, 1001)
    }

    func testCancellationUnblocksProducerAndRetainsExitEvent() async {
        let stream = BoundedEventStream<Int>(maximumBytes: 100, maximumCount: 1)
        let finished = DispatchSemaphore(value: 0)
        stream.yield(1, bytes: 100)
        DispatchQueue.global().async {
            stream.yield(2, bytes: 100)
            stream.finish(with: 3)
            finished.signal()
        }
        stream.cancelPendingProducers()
        XCTAssertEqual(finished.wait(timeout: .now() + 2), .success)
        var values: [Int] = []
        for await value in stream { values.append(value) }
        XCTAssertEqual(values, [1, 3])
    }

    func testTransportFloodHasBoundedResidentMemoryAndNoDroppedEvents() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let executable = folder.appendingPathComponent("flood")
        try """
        #!/usr/bin/python3
        import json,sys
        for i in range(20000):
            sys.stdout.write(json.dumps({'type':'test','index':i,'text':'x'*8000})+'\\n')
        sys.stdout.flush()
        """.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let baseline = residentMemory()
        let transport = BriefTransport()
        defer { transport.stop() }
        let events = try transport.run(project: Project(name: "Flood", path: folder.path), executable: executable.path, sessionID: UUID().uuidString, resume: false)
        try await Task.sleep(for: .milliseconds(100))
        var count = 0
        var peak = residentMemory()
        var exit: Int32?
        for await event in events {
            switch event {
            case .decoded(let decoded):
                XCTAssertEqual(decoded.value["index"] as? Int, count)
                count += 1
                if count % 500 == 0 { peak = max(peak, residentMemory()) }
            case .exit(let code): exit = code
            case .stderr: break
            }
        }
        XCTAssertEqual(count, 20000)
        XCTAssertEqual(exit, 0)
        let growth = peak > baseline ? peak - baseline : 0
        print("Transport stress: 160 MB payload delivered, peak resident growth \(growth / 1_048_576) MiB")
        XCTAssertLessThan(growth, 192 * 1_048_576)
    }

    @MainActor
    func testFormulaRendererReusesOneViewAndProducesVisibleSnapshots() async throws {
        let renderer = FormulaSnapshotRenderer.shared
        let result = await renderer.render(.init(source: "x^2 + y^2 = z^2", display: true, width: 500))
        let snapshot = try XCTUnwrap(result)
        XCTAssertGreaterThan(snapshot.height, 20)
        XCTAssertEqual(renderer.pendingCount, 0)
        let cached = await renderer.render(.init(source: "x^2 + y^2 = z^2", display: true, width: 500))
        XCTAssertTrue(snapshot === cached)
        let image = try XCTUnwrap(snapshot.image.tiffRepresentation)
        try image.write(to: FileManager.default.temporaryDirectory.appendingPathComponent("research-desk-formula-check.tiff"))
    }

    func testFullResolutionImageStillHasADecodedPixelLimit() throws {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4200, pixelsHigh: 4200, bitsPerSample: 1, samplesPerPixel: 1, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceWhite, bytesPerRow: 0, bitsPerPixel: 0))
        let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let content = PreviewContent(data: data, extension: "png", fullResolution: true)
        let image = try XCTUnwrap(content.image)
        XCTAssertLessThanOrEqual(image.representations.first!.pixelsWide, 4096)
        XCTAssertLessThanOrEqual(image.representations.first!.pixelsHigh, 4096)
    }

    func testStoppingTransportReleasesReadersEvenWhenChildKeepsPipesOpen() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let executable = folder.appendingPathComponent("inherited-pipes")
        try """
        #!/usr/bin/python3
        import subprocess,json
        child=subprocess.Popen(['/bin/sleep','20'])
        print(json.dumps({'pid':child.pid}),flush=True)
        """.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let transport = BriefTransport()
        let events = try transport.run(project: Project(name: "Pipes", path: folder.path), executable: executable.path, sessionID: UUID().uuidString, resume: false)
        var child: Int32?
        defer { transport.stop(); if let child { Darwin.kill(child, SIGTERM) } }
        let start = Date()
        for await event in events {
            if case .decoded(let value) = event {
                child = (value.value["pid"] as? NSNumber)?.int32Value
                transport.stop()
            }
        }
        XCTAssertNotNil(child)
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
    }

    private func residentMemory() -> UInt64 {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return status == KERN_SUCCESS ? UInt64(info.resident_size) : 0
    }
}
