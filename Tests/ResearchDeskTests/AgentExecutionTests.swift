import XCTest
@testable import ResearchDesk

final class AgentExecutionTests: XCTestCase {
    func testRemoteProjectSupportsLocalProcessWithoutLocalProjectCopy() throws {
        let project = Project(name: "Server research", path: "/srv/research", host: "research-server")
        let locations = AgentProjectLocations(project: project)
        let local = try XCTUnwrap(locations.workingProject(for: project, remote: false))
        let remote = try XCTUnwrap(locations.workingProject(for: project, remote: true))
        XCTAssertEqual(remote, project)
        XCTAssertFalse(local.isRemote)
        XCTAssertEqual(local.id, project.id)
        XCTAssertEqual(local.path, AgentProjectLocations.localConversationDirectory(project).path)
        XCTAssertNotEqual(local.path, project.path)
        let context = AgentProjectLocations.remoteWorkspaceContext(execution: local, workspace: project)
        XCTAssertTrue(context.contains("research-server"))
        XCTAssertTrue(context.contains("/srv/research"))
        XCTAssertTrue(context.contains("not a local project copy"))
        XCTAssertTrue(AgentProjectLocations.remoteWorkspaceContext(execution: remote, workspace: project).isEmpty)
    }

    @MainActor
    func testLocalSessionKeepsRemoteWorkspaceAndLocationsPersist() throws {
        let name = "ResearchDesk.ExecutionTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let project = Project(name: "Server", path: "/srv/project", host: "server")
        let store = BriefAgentStore(defaults: defaults)
        let locations = AgentProjectLocations(project: project)
        store.saveLocations(locations, for: project)
        let restored = BriefAgentStore(defaults: defaults)
        XCTAssertEqual(restored.locations(for: project), locations)
        let local = try XCTUnwrap(locations.workingProject(for: project, remote: false))
        let chat = store.create(for: project, workingProject: local)
        XCTAssertFalse(chat.project.isRemote)
        XCTAssertEqual(chat.workspaceProject, project)
        XCTAssertEqual(store.chats(for: project).count, 1)
        let destinations = store.discoveryProjects(for: project)
        XCTAssertEqual(Set(destinations.map(\.host)), ["", "server"])
    }

    func testSavedSessionKeepsExecutionMachineAndReadsLegacyRecords() throws {
        let project = Project(name: "Server", path: "/srv/project", host: "server")
        let saved = SavedAgentSession(agent: "claude", id: UUID().uuidString, modified: Date(), workspace: "/tmp/conversation", executionHost: "")
        let decoded = try JSONDecoder().decode(SavedAgentSession.self, from: JSONEncoder().encode(saved))
        XCTAssertEqual(decoded.workingProject(in: project).host, "")
        XCTAssertEqual(decoded.workingProject(in: project).path, "/tmp/conversation")
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(saved)) as? [String: Any])
        object.removeValue(forKey: "executionHost")
        let legacy = try JSONDecoder().decode(SavedAgentSession.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(legacy.workingProject(in: project).host, "server")
        XCTAssertNotEqual(legacy.executionKey, saved.executionKey)
    }

    func testLocalProjectNeedsRemoteHostAndAbsolutePathForServerExecution() {
        let project = Project(name: "Local", path: "/tmp/local")
        var locations = AgentProjectLocations(project: project)
        XCTAssertNil(locations.workingProject(for: project, remote: true))
        locations.remoteHost = "server"; locations.remotePath = "relative"
        XCTAssertNil(locations.workingProject(for: project, remote: true))
        locations.remotePath = "/srv/local"
        XCTAssertEqual(locations.workingProject(for: project, remote: true)?.host, "server")
        locations.remoteHost = "-oProxyCommand=bad"
        XCTAssertNil(locations.workingProject(for: project, remote: true))
    }
}
