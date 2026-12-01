import Foundation

struct ChatContextUsage: Equatable {
    var tokens: Int?
    var limit: Int?
    var compacted = false
    private var reportedModel: String?
    mutating func modelChanged() { limit = nil; reportedModel = nil }
    mutating func didCompact() { tokens = nil; compacted = true }
    var warningThreshold: Int { limit.map { max(1, $0 * 3 / 4) } ?? 150_000 }
    var isLarge: Bool { (tokens ?? 0) >= warningThreshold }
    mutating func observe(_ event: [String: Any]) {
        guard event["parent_tool_use_id"] as? String == nil, event["isSidechain"] as? Bool != true else { return }
        if event["type"] as? String == "system", event["subtype"] as? String == "compact_boundary" { didCompact() }
        if event["type"] as? String == "assistant", let message = event["message"] as? [String: Any],
           let usage = message["usage"] as? [String: Any], usage["input_tokens"] != nil {
            if let model = message["model"] as? String, model != reportedModel {
                limit = nil; reportedModel = model
            }
            compacted = false
            tokens = ["input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens", "output_tokens"]
                .reduce(0) { $0 + max(0, (usage[$1] as? NSNumber)?.intValue ?? 0) }
        }
        if let models = event["modelUsage"] as? [String: [String: Any]] {
            let active = (event["model"] as? String) ?? reportedModel
            let model = active.flatMap { models[$0] } ?? (models.count == 1 ? models.values.first : nil)
            if let reported = (model?["contextWindow"] as? NSNumber)?.intValue, reported > 0 { limit = reported }
        }
    }
    var label: String {
        guard let tokens else { return compacted ? "Context compacted: awaiting updated token count" : "Context: awaiting token count" }
        let count = tokens.formatted()
        return "Context: " + count + (limit.map { " / " + $0.formatted() } ?? "") + " tokens"
    }
    static func handoff(from chatID: String, project: Project, draft: String, agent: String = "claude") -> String {
        if agent == "gemini" { return "Continue the work from Gemini conversation \(chatID) in \(project.path). Ask me for any missing context.\n\nNew instructions:\n" + draft }
        if agent == "codex" { return "Continue from Codex conversation \(chatID).\nWorkspace: \(project.path) on \(project.isRemote ? project.host : "this Mac").\nRecover the relevant goals and next steps from that session in <CODEX_HOME or ~/.codex>/sessions, if available. Read only relevant portions and summarize what you need. If unavailable, ask me for the missing context.\n\nNew instructions:\n" + draft }
        return "Continue from Claude Code conversation \(chatID).\nWorkspace: \(project.path)\(project.isRemote ? " on " + project.host : " on this Mac").\nRecover the relevant goals, decisions, and next steps from that session's saved transcript (<CLAUDE_CONFIG_DIR or ~/.claude>/projects/*/\(chatID).jsonl). Read only the relevant portions and summarize what you need; keep this new chat's context concise. If the transcript is unavailable, ask me for the missing context.\n\nNew instructions:\n" + draft
    }
}
