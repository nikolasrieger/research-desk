import Foundation

/// Presentation only. Provider transcripts remain intact for resuming a session.
enum ConversationDisplay {
    static func instruction(_ source: String) -> String {
        var text = source
        for tag in ["research-desk-job-registration", "research-desk-remote-workspace"] {
            text = text.replacingOccurrences(of: "<" + tag + ">[\\s\\S]*?(?:</" + tag + ">|$)", with: "", options: .regularExpression)
        }
        if text.contains("<task-notification>") {
            if let summary = capture("<summary>([\\s\\S]*?)</summary>", in: text) {
                return String(summary.replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">").prefix(240))
            }
            return "Background task update"
        }
        if text.hasPrefix("Continue from "), let range = text.range(of: "New instructions:") {
            text = String(text[range.upperBound...])
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static func isBackgroundUpdate(_ source: String) -> Bool { source.contains("<task-notification>") }
    static func title(_ source: String) -> String {
        let text = instruction(source)
        if text.isEmpty || text.hasPrefix("Continue from ") { return "Continued conversation" }
        return String(text.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ").prefix(90))
    }
    private static func capture(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }
}
