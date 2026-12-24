import Foundation

struct ProjectSSHConnection: Codable, Hashable, Identifiable {
    let host: String
    let path: String
    var id: String { host + ":" + path }

    init(host: String, path: String) {
        self.host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        var path = path.trimmingCharacters(in: .whitespacesAndNewlines)
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        self.path = path
    }
    var isValid: Bool {
        !host.hasPrefix("-") && host.range(of: #"^[a-zA-Z0-9._@-]+$"#, options: .regularExpression) != nil &&
        path.hasPrefix("/") && !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
    }
    func project(in root: Project) -> Project {
        var project = root
        project.host = host; project.path = path
        return project
    }
}

extension AgentProjectLocations {
    func sshConnections(for project: Project) -> [ProjectSSHConnection] {
        var result: [ProjectSSHConnection] = []
        let primary = project.isRemote ? [ProjectSSHConnection(host: project.host, path: project.path)] : []
        for connection in primary + [ProjectSSHConnection(host: remoteHost, path: remotePath)] + (additionalConnections ?? []) {
            let normalized = ProjectSSHConnection(host: connection.host, path: connection.path)
            if normalized.isValid && !result.contains(where: { $0.id == normalized.id }) { result.append(normalized) }
        }
        return result
    }
    @discardableResult
    mutating func addSSHConnection(_ connection: ProjectSSHConnection, for project: Project) -> Bool {
        guard connection.isValid, !sshConnections(for: project).contains(where: { $0.id == connection.id }) else { return false }
        additionalConnections = (additionalConnections ?? []) + [connection]
        return true
    }
    @discardableResult
    mutating func removeSSHConnection(_ connection: ProjectSSHConnection, for project: Project) -> Bool {
        if project.isRemote && connection.id == ProjectSSHConnection(host: project.host, path: project.path).id { return false }
        guard sshConnections(for: project).contains(where: { $0.id == connection.id }) else { return false }
        if ProjectSSHConnection(host: remoteHost, path: remotePath).id == connection.id { remoteHost = ""; remotePath = "" }
        additionalConnections = additionalConnections?.filter { $0.id != connection.id }
        return true
    }
    static func sessionProjects(for project: Project, remote: Bool, connection: ProjectSSHConnection?) -> (execution: Project, workspace: Project)? {
        if remote {
            guard let connection, connection.isValid else { return nil }
            let working = connection.project(in: project)
            return (working, working)
        }
        if let connection {
            guard connection.isValid else { return nil }
            var local = project
            local.host = ""; local.path = localConversationDirectory(project).path
            return (local, connection.project(in: project))
        }
        guard !project.isRemote else { return nil }
        return (project, project)
    }
}
