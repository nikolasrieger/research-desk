import XCTest
@testable import ResearchDesk

final class ProjectSSHConnectionsTests: XCTestCase {
    func testConnectionsIncludePrimaryAndMigrateLegacySingleLocation() throws {
        let project = Project(name: "Research", path: "/srv/research/", host: "login")
        let legacy = Data(#"{"remoteHost":"worker","remotePath":"/data/research"}"#.utf8)
        let locations = try JSONDecoder().decode(AgentProjectLocations.self, from: legacy)
        XCTAssertEqual(locations.sshConnections(for: project).map(\.id), ["login:/srv/research", "worker:/data/research"])
    }

    func testAddRejectsDuplicatesAndInvalidConnectionsButAllowsMultipleFoldersPerHost() {
        let project = Project(name: "Research", path: "/srv/project", host: "login")
        var locations = AgentProjectLocations(project: project)
        XCTAssertFalse(locations.addSSHConnection(.init(host: "login", path: "/srv/project/"), for: project))
        XCTAssertFalse(locations.addSSHConnection(.init(host: "-oBad", path: "/srv/project"), for: project))
        XCTAssertFalse(locations.addSSHConnection(.init(host: "worker", path: "relative"), for: project))
        XCTAssertTrue(locations.addSSHConnection(.init(host: "worker", path: "/data/a"), for: project))
        XCTAssertTrue(locations.addSSHConnection(.init(host: "worker", path: "/data/b"), for: project))
        XCTAssertEqual(locations.sshConnections(for: project).count, 3)
        XCTAssertFalse(locations.removeSSHConnection(.init(host: "login", path: "/srv/project"), for: project))
        XCTAssertTrue(locations.removeSSHConnection(.init(host: "worker", path: "/data/a"), for: project))
        XCTAssertEqual(locations.sshConnections(for: project).map(\.id), ["login:/srv/project", "worker:/data/b"])
    }

    func testRemovingLegacyConnectionDoesNotRestoreItOnReload() throws {
        let project = Project(name: "Local", path: "/tmp/research")
        var locations = AgentProjectLocations(project: project)
        locations.remoteHost = "worker"; locations.remotePath = "/data/research"
        XCTAssertTrue(locations.removeSSHConnection(.init(host: "worker", path: "/data/research"), for: project))
        let reopened = try JSONDecoder().decode(AgentProjectLocations.self, from: JSONEncoder().encode(locations))
        XCTAssertTrue(reopened.sshConnections(for: project).isEmpty)
    }

    @MainActor
    func testConnectionsPersistPerProjectAndDoNotStopExistingSessions() throws {
        let domain = "ResearchDesk.Connections." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let first = Project(name: "First", path: "/srv/first", host: "login")
        let second = Project(name: "Second", path: "/srv/second", host: "login")
        let extra = ProjectSSHConnection(host: "worker", path: "/data/first")
        let store = BriefAgentStore(defaults: defaults)
        store.addSSHConnection(extra, for: first)
        let reopened = BriefAgentStore(defaults: defaults)
        XCTAssertEqual(reopened.sshConnections(for: first).count, 2)
        XCTAssertEqual(reopened.sshConnections(for: second).count, 1)
        XCTAssertEqual(Set(reopened.discoveryProjects(for: first).map(\.host)), ["", "login", "worker"])
        let chat = store.create(for: first, workingProject: extra.project(in: first))
        chat.running = true
        store.removeSSHConnection(extra, for: first)
        XCTAssertTrue(chat.running)
        XCTAssertEqual(chat.project.host, "worker")
        XCTAssertEqual(store.sshConnections(for: first).count, 1)
        XCTAssertEqual(BriefAgentStore(defaults: defaults).sshConnections(for: first).count, 1)
    }

    func testExecutionAndWorkspaceAreSelectedIndependently() throws {
        let project = Project(name: "Research", path: "/srv/project", host: "login")
        let worker = ProjectSSHConnection(host: "worker", path: "/data/project")
        let remote = try XCTUnwrap(AgentProjectLocations.sessionProjects(for: project, remote: true, connection: worker))
        XCTAssertEqual(remote.execution.host, "worker")
        XCTAssertEqual(remote.execution.path, "/data/project")
        XCTAssertEqual(remote.execution, remote.workspace)
        let local = try XCTUnwrap(AgentProjectLocations.sessionProjects(for: project, remote: false, connection: worker))
        XCTAssertFalse(local.execution.isRemote)
        XCTAssertEqual(local.execution.path, AgentProjectLocations.localConversationDirectory(project).path)
        XCTAssertEqual(local.workspace.host, "worker")
        XCTAssertEqual(local.workspace.path, "/data/project")
        XCTAssertNil(AgentProjectLocations.sessionProjects(for: project, remote: true, connection: nil))
    }

    @MainActor
    func testLocalSessionTargetSurvivesHistoryDiscoveryAndConnectionRemoval() throws {
        let domain = "ResearchDesk.SessionTargets." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let project = Project(name: "Research", path: "/srv/project", host: "login")
        let worker = ProjectSSHConnection(host: "worker", path: "/data/project")
        let targets = try XCTUnwrap(AgentProjectLocations.sessionProjects(for: project, remote: false, connection: worker))
        let store = BriefAgentStore(defaults: defaults)
        store.addSSHConnection(worker, for: project)
        let chat = store.create(for: project, workingProject: targets.execution, workspaceProject: targets.workspace)
        store.remember(chat, for: project)
        store.removeSSHConnection(worker, for: project)
        let discovered = SavedAgentSession(agent: "claude", id: chat.sessionID, modified: Date(), workspace: chat.project.path, executionHost: "")
        let restored = BriefAgentStore(defaults: defaults).storedTarget(for: discovered)
        XCTAssertEqual(restored.targetProject(in: project).host, "worker")
        XCTAssertEqual(restored.targetProject(in: project).path, "/data/project")
        XCTAssertFalse(restored.workingProject(in: project).isRemote)
    }

    @MainActor
    func testSettingsTabRestores() throws {
        let domain = "ResearchDesk.SettingsTab." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let projectID = UUID()
        let model = DeskModel(defaults: defaults, loadWorkspace: false)
        model.projectTabs[projectID] = 8
        XCTAssertEqual(DeskModel(defaults: defaults, loadWorkspace: false).projectTabs[projectID], 8)
    }
}
