import SwiftUI

struct ClaudeUsageWindow: Codable, Sendable {
    let utilization: Double
    let resetsAt: Date?
    var used: Double { min(100, max(0, utilization)) }
    var remaining: Double { 100 - used }
}
struct ClaudeUsageReading: Codable, Sendable {
    let session: ClaudeUsageWindow?
    let weekly: ClaudeUsageWindow?
    let date: Date

    static func parse(_ data: Data, date: Date = Date()) throws -> Self {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ResearchError.message("Claude returned an invalid usage response.")
        }
        let formatter = ISO8601DateFormatter()
        func window(_ key: String, kind: String) -> ClaudeUsageWindow? {
            let legacy = object[key] as? [String: Any]
            let limits = object["limits"] as? [[String: Any]] ?? []
            let value = limits.first { $0["kind"] as? String == kind }
            guard let percent = (value?["percent"] as? NSNumber ?? legacy?["utilization"] as? NSNumber)?.doubleValue, percent.isFinite else { return nil }
            var reset: Date?
            if let text = value?["resets_at"] as? String ?? legacy?["resets_at"] as? String {
                formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                reset = formatter.date(from: text)
                if reset == nil { formatter.formatOptions = [.withInternetDateTime]; reset = formatter.date(from: text) }
            }
            return ClaudeUsageWindow(utilization: percent, resetsAt: reset)
        }
        let reading = Self(session: window("five_hour", kind: "session"), weekly: window("seven_day", kind: "weekly_all"), date: date)
        guard reading.session != nil || reading.weekly != nil else { throw ResearchError.message("No subscription usage limits were reported for this account.") }
        return reading
    }
    static func localCache() -> Self? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let config = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"].map { URL(fileURLWithPath: $0).appendingPathComponent(".claude.json") } ?? home.appendingPathComponent(".claude.json")
        guard let data = try? Data(contentsOf: config),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cache = object["cachedUsageUtilization"] as? [String: Any],
              let usage = cache["utilization"],
              let timestamp = cache["fetchedAtMs"] as? Double,
              let payload = try? JSONSerialization.data(withJSONObject: usage) else { return nil }
        return try? parse(payload, date: Date(timeIntervalSince1970: timestamp / 1000))
    }
}

struct AgentUsageBar: Identifiable, Sendable {
    let id: String
    let used: Double
    let reset: Date?
}

struct AgentUsageResult: Sendable {
    let bars: [AgentUsageBar]
    let date: Date
}

enum AgentUsageReader {
    static func read(_ provider: String) throws -> AgentUsageResult {
        if provider == "claude" {
            guard let executable = AgentLocator.executable("claude") else {
                throw ResearchError.message("claude was not found on this Mac.")
            }
            let output = Command.run(executable, ["-p", "/usage"], timeout: 45, maxOutput: 200_000)
            if output.2 == 0, let live = parseClaudeText(output.0) { return AgentUsageResult(bars: live, date: Date()) }
            guard let cached = ClaudeUsageReading.localCache() else {
                throw ResearchError.message("Could not read Claude usage. Open Claude Code and run /usage.")
            }
            let bars = [("Current session", cached.session), ("Weekly · all models", cached.weekly)].compactMap { label, window in
                window.map { AgentUsageBar(id: label, used: $0.used, reset: $0.resetsAt) }
            }
            return AgentUsageResult(bars: bars, date: cached.date)
        }
        guard let executable = AgentLocator.executable(provider) else {
            throw ResearchError.message((provider == "gemini" ? "agy" : provider) + " was not found on this Mac.")
        }
        let output: (String, String, Int32)
        if provider == "gemini" {
            output = Command.run(executable, ["usage", "--json"], timeout: 30, maxOutput: 500_000)
        } else {
            output = Command.run("/usr/bin/env", ["python3", "-c", codexScript, executable], timeout: 30, maxOutput: 500_000)
        }
        guard output.2 == 0 else { throw ResearchError.message("Could not read usage from " + (provider == "gemini" ? "Antigravity" : "Codex") + ". " + String(output.1.suffix(400))) }
        guard let data = output.0.data(using: .utf8) else { throw ResearchError.message("Invalid usage response.") }
        let bars = try provider == "gemini" ? parseAntigravity(data) : parseCodex(data)
        guard !bars.isEmpty else { throw ResearchError.message("The CLI did not report any usage limits for this account.") }
        return AgentUsageResult(bars: bars, date: Date())
    }
    /// Parses the text printed by `claude -p /usage`.
    static func parseClaudeText(_ text: String, now: Date = Date()) -> [AgentUsageBar]? {
        guard let regex = try? NSRegularExpression(pattern: #"^(Current session|Current week \(all models\)):\s*([0-9.]+)%\s*used(?:\s*·\s*resets\s+([^(]+?)\s*(?:\(([^)]+)\))?)?\s*$"#) else { return nil }
        var bars: [AgentUsageBar] = []
        for line in text.split(whereSeparator: \.isNewline).map(String.init) {
            let range = NSRange(line.startIndex..., in: line)
            guard let match = regex.firstMatch(in: line, range: range), let used = Double(capture(line, match, 2) ?? "") else { continue }
            let label = capture(line, match, 1) == "Current session" ? "Current session" : "Weekly · all models"
            let reset = capture(line, match, 3).flatMap { parseReset($0, zone: capture(line, match, 4), now: now) }
            bars.append(AgentUsageBar(id: label, used: min(100, max(0, used)), reset: reset))
        }
        return bars.isEmpty ? nil : bars
    }
    private static func capture(_ line: String, _ match: NSTextCheckingResult, _ index: Int) -> String? {
        guard match.range(at: index).location != NSNotFound, let range = Range(match.range(at: index), in: line) else { return nil }
        return String(line[range])
    }
    static func parseReset(_ text: String, zone: String?, now: Date) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone.flatMap { TimeZone(identifier: $0) } ?? .current
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        let cleaned = text.trimmingCharacters(in: .whitespaces).uppercased()
        for format in ["MMM d 'AT' h:mma", "MMM d 'AT' ha", "h:mma", "ha"] {
            formatter.dateFormat = format
            guard let parsed = formatter.date(from: cleaned) else { continue }
            let parts = calendar.dateComponents([.month, .day, .hour, .minute], from: parsed)
            let hasDay = format.hasPrefix("MMM")
            var target = calendar.dateComponents([.year, .month, .day], from: now)
            if hasDay { target.month = parts.month; target.day = parts.day }
            target.hour = parts.hour; target.minute = parts.minute
            guard var date = calendar.date(from: target) else { return nil }
            if date < now.addingTimeInterval(-3600) {
                date = calendar.date(byAdding: hasDay ? .year : .day, value: 1, to: date) ?? date
            }
            return date
        }
        return nil
    }
    static func parseAntigravity(_ data: Data) throws -> [AgentUsageBar] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let command = object["command"] as? [String: Any], let info = command["data"] as? [String: Any],
              let groups = info["groups"] as? [[String: Any]] else { throw ResearchError.message("Antigravity returned an unrecognized usage response.") }
        let formatter = ISO8601DateFormatter()
        return groups.flatMap { group -> [AgentUsageBar] in
            let name = group["name"] as? String ?? "Gemini"
            return (group["buckets"] as? [[String: Any]] ?? []).compactMap { bucket in
                guard let fraction = (bucket["remaining_fraction"] as? NSNumber)?.doubleValue, fraction.isFinite else { return nil }
                let label = name + " · " + (bucket["name"] as? String ?? "Usage")
                let reset = (bucket["reset_time"] as? String).flatMap { formatter.date(from: $0) }
                return AgentUsageBar(id: label, used: min(100, max(0, (1 - fraction) * 100)), reset: reset)
            }
        }
    }
    static func parseCodex(_ data: Data) throws -> [AgentUsageBar] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let limits = object["rateLimits"] as? [String: Any] else { throw ResearchError.message("Codex returned an unrecognized usage response.") }
        return [("primary", "Session"), ("secondary", "Weekly")].compactMap { key, label in
            guard let window = limits[key] as? [String: Any], let used = (window["usedPercent"] as? NSNumber)?.doubleValue, used.isFinite else { return nil }
            let reset = (window["resetsAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
            return AgentUsageBar(id: label, used: min(100, max(0, used)), reset: reset)
        }
    }
    private static let codexScript = #"""
import json, subprocess, sys
p = subprocess.Popen([sys.argv[1], 'app-server'], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
def send(x):
    p.stdin.write(json.dumps(x)+'\n'); p.stdin.flush()
def receive(wanted):
    for line in p.stdout:
        try: obj = json.loads(line)
        except ValueError: continue
        if obj.get('id') == wanted:
            if 'error' in obj: raise RuntimeError(obj['error'].get('message', 'Request failed'))
            return obj.get('result', {})
    raise RuntimeError('Codex disconnected')
try:
    send({'id': 1, 'method': 'initialize', 'params': {'clientInfo': {'name': 'research_desk', 'title': 'Research Desk', 'version': '1.0'}}})
    receive(1)
    send({'method': 'initialized'})
    send({'id': 2, 'method': 'account/rateLimits/read', 'params': {}})
    print(json.dumps(receive(2)))
finally:
    p.terminate()
"""#
}

struct ClaudeUsagePane: View {
    @Environment(\.dismiss) private var dismiss
    @State private var provider = "claude"
    @State private var result: AgentUsageResult?
    @State private var error = ""
    @State private var loading = false
    @State private var requestID = UUID()

    private static let providers: [DeskSegmented<String>.Option] = [
        .init(value: "claude", title: "Claude", symbol: "sparkle"),
        .init(value: "codex", title: "Codex", symbol: "chevron.left.forwardslash.chevron.right"),
        .init(value: "gemini", title: "Antigravity", symbol: "orbit")
    ]

    var body: some View {
        VStack(spacing: 0) {
            DeskSettingsHeader(title: "Agent usage", subtitle: "Limits and remaining capacity", symbol: "chart.bar", dismiss: { dismiss() }) {
                if loading { ProgressView().controlSize(.small) }
                DeskIconButton(symbol: "arrow.clockwise", label: "Refresh usage") { refresh() }.disabled(loading)
            }
            Divider().overlay(DeskStyle.edge)
            DeskSettingsContent {
                VStack(spacing: 18) {
                    DeskSegmented(selection: $provider, options: Self.providers)
                    VStack(spacing: 12) {
                        if let result {
                            ForEach(result.bars) { bar in usageCard(bar) }
                        } else if loading {
                            ForEach(0..<2, id: \.self) { _ in
                                RoundedRectangle(cornerRadius: DeskRadius.card, style: .continuous)
                                    .fill(Color.white.opacity(0.035)).frame(height: 106)
                            }
                        } else if error.isEmpty {
                            Text("No usage available.").font(DeskTypography.control)
                                .foregroundStyle(DeskStyle.muted).padding(.vertical, 24)
                        }
                        if !error.isEmpty { DeskErrorBanner(message: error, title: "Could not read usage") }
                    }
                }.padding(24)
            }
        }.deskSettingsSheet()
            .onAppear { refresh() }
            .onChange(of: provider) { _, _ in refresh() }
    }

    private func usageCard(_ bar: AgentUsageBar) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(bar.id).font(DeskTypography.label).foregroundStyle(DeskStyle.muted)
                Spacer()
                Text("\(Int((100 - bar.used).rounded()))%").font(DeskTypography.metric).foregroundStyle(DeskStyle.accent)
                Text("left").font(DeskTypography.caption).foregroundStyle(DeskStyle.muted)
            }
            DeskMeter(fraction: bar.used / 100)
                .accessibilityElement().accessibilityLabel(bar.id).accessibilityValue("\(Int(bar.used.rounded())) percent used")
            HStack {
                Text("\(Int(bar.used.rounded()))% used")
                Spacer()
                if let reset = bar.reset { Label("Resets \(reset.formatted(date: .abbreviated, time: .shortened))", systemImage: "clock") }
            }.font(DeskTypography.caption).foregroundStyle(DeskStyle.muted)
        }
        .deskCard()
        .transition(.opacity.combined(with: .move(edge: .bottom)))
    }

    private func refresh() {
        let id = UUID(); requestID = id
        let selected = provider
        result = nil; error = ""; loading = true
        Task {
            let response = await Task.detached { Result { try AgentUsageReader.read(selected) } }.value
            guard requestID == id else { return }
            switch response {
            case .success(let value): result = value
            case .failure(let failure): error = failure.localizedDescription
            }
            loading = false
        }
    }
}
