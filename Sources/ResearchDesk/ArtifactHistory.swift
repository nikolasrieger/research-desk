import Foundation

/// Recent original paths and links are stored per workspace, never temporary snapshots.
enum ArtifactHistory {
    static let limit = 50
    private static func key(_ project: Project) -> String { "artifactHistory." + project.id.uuidString }
    static func load(project: Project, defaults: UserDefaults) -> [String] {
        defaults.stringArray(forKey: key(project)) ?? []
    }
    @discardableResult
    static func remember(_ value: String, project: Project, defaults: UserDefaults) -> [String] {
        let path = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return load(project: project, defaults: defaults) }
        let result = Array(([path] + load(project: project, defaults: defaults).filter { $0 != path }).prefix(limit))
        defaults.set(result, forKey: key(project))
        return result
    }
    @discardableResult
    static func remove(_ value: String, project: Project, defaults: UserDefaults) -> [String] {
        let result = load(project: project, defaults: defaults).filter { $0 != value }
        defaults.set(result, forKey: key(project))
        return result
    }
    static func title(_ value: String) -> String {
        if let url = URL(string: value), url.scheme != nil {
            return url.lastPathComponent.isEmpty ? (url.host ?? value) : url.lastPathComponent
        }
        let name = (value as NSString).lastPathComponent
        return name.isEmpty ? value : name
    }
}
