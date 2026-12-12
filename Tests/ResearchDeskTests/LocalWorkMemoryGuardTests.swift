import XCTest
import Darwin
@testable import ResearchDesk

final class LocalWorkMemoryGuardTests: XCTestCase {
    private let gib: UInt64 = 1_073_741_824
    private func process(_ pid: Int32, gib: Double, stopped: Bool = false) -> LocalProcessMemory {
        .init(identity: .init(pid: pid, seconds: 100, microseconds: 0), parent: 1, name: "python", bytes: UInt64(gib * 1_073_741_824), stopped: stopped)
    }

    func testIndividualAndCombinedBudgetsAndResumeAllowance() {
        let policy = LocalMemoryPolicy(physicalMemory: 24 * gib)
        XCTAssertEqual(policy.processLimit, 8 * gib)
        XCTAssertEqual(policy.aggregateLimit, 12 * gib)
        let large = process(10, gib: 9)
        XCTAssertEqual(policy.candidate(in: [large], previous: [:], allowances: [:])?.identity, large.identity)
        XCTAssertNil(policy.candidate(in: [large], previous: [:], allowances: [large.identity: 10 * gib]))
        let paused = process(10, gib: 9, stopped: true)
        let stable = process(11, gib: 4)
        XCTAssertNil(policy.candidate(in: [paused, stable], previous: [stable.identity: stable.bytes], allowances: [:]))
        let growing = process(11, gib: 4.1)
        XCTAssertEqual(policy.candidate(in: [paused, growing], previous: [stable.identity: stable.bytes], allowances: [:])?.identity, growing.identity)
        XCTAssertNil(policy.candidate(in: [process(12, gib: 1)], previous: [:], allowances: [:]))
    }

    func testOwnedChildCanBePausedAndResumedAndPIDReuseIsRejected() async throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        child.arguments = ["-c", "import time; data=bytearray(24*1024*1024); time.sleep(30)"]
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        try child.run()
        defer {
            Darwin.kill(child.processIdentifier, SIGCONT)
            if child.isRunning { child.terminate(); child.waitUntilExit() }
        }
        try await Task.sleep(for: .milliseconds(200))
        let snapshot = try XCTUnwrap(LocalProcessMemory.read(child.processIdentifier))
        XCTAssertGreaterThan(snapshot.bytes, 10 * 1_048_576)
        let descendants = LocalProcessMemory.descendants(root: getpid(), known: [])
        XCTAssertTrue(descendants.contains { $0.identity == snapshot.identity })
        XCTAssertTrue(snapshot.signal(SIGSTOP))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(try XCTUnwrap(LocalProcessMemory.read(child.processIdentifier)).stopped)
        XCTAssertTrue(snapshot.signal(SIGCONT))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(try XCTUnwrap(LocalProcessMemory.read(child.processIdentifier)).stopped)
        let stale = LocalProcessMemory(identity: .init(pid: snapshot.identity.pid, seconds: snapshot.identity.seconds + 1, microseconds: snapshot.identity.microseconds), parent: snapshot.parent, name: snapshot.name, bytes: snapshot.bytes, stopped: false)
        XCTAssertFalse(stale.signal(SIGSTOP))
    }
}
