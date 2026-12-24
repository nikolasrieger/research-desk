import XCTest
import Combine
@testable import ResearchDesk

final class ProjectSSHConnectionDraftTests: XCTestCase {
    @MainActor
    func testPresentationStartsWithAvailableHostsAndSelectionCanChange() {
        let draft = ProjectSSHConnectionDraft(hosts: ["login", "worker", "gpu"])
        XCTAssertEqual(draft.hosts, ["login", "worker", "gpu"])
        XCTAssertEqual(draft.selectedHost, "login")
        var changes = 0
        let observation = draft.objectWillChange.sink { changes += 1 }
        draft.selectedHost = "gpu"
        draft.path = "/data/project"
        XCTAssertEqual(draft.selectedHost, "gpu")
        XCTAssertEqual(changes, 2)
        XCTAssertEqual(ProjectSSHConnection(host: draft.selectedHost, path: draft.path).id, "gpu:/data/project")
        withExtendedLifetime(observation) {}
    }

    @MainActor
    func testReopeningUsesFreshHostSnapshotAndDoesNotReusePreviousFields() {
        let previous = ProjectSSHConnectionDraft(hosts: ["login"])
        previous.path = "/old/project"
        let reopened = ProjectSSHConnectionDraft(hosts: ["worker", "gpu"])
        XCTAssertNotEqual(previous.id, reopened.id)
        XCTAssertEqual(reopened.hosts, ["worker", "gpu"])
        XCTAssertEqual(reopened.selectedHost, "worker")
        XCTAssertTrue(reopened.path.isEmpty)
    }
}
