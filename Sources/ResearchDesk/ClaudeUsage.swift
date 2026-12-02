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
    let note: String
}

enum AgentUsageReader {
    static func read(_ provider: String) throws -> AgentUsageResult {
        if provider == "claude" {
            guard let cached = ClaudeUsageReading.localCache() else {
                throw ResearchError.message("No cached Claude usage is available. Open Claude Code and run /usage first.")
            }
            let bars = [("Current session", cached.session), ("Weekly · all models", cached.weekly)].compactMap { label, window in
                window.map { AgentUsageBar(id: label, used: $0.used, reset: $0.resetsAt) }
            }
            return AgentUsageResult(bars: bars, date: cached.date, note: "Cached by Claude Code. Run /usage in Claude to update it.")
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
        return AgentUsageResult(bars: bars, date: Date(), note: "Reported by the local CLI account.")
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

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Text("Agent usage").font(.title2)
                Spacer()
                if loading { ProgressView().controlSize(.small) }
                Button { refresh() } label: { Image(systemName: "arrow.clockwise") }
                    .help("Refresh usage").accessibilityLabel("Refresh usage").disabled(loading)
                Button { dismiss() } label: { Image(systemName: "xmark") }
                    .help("Close").accessibilityLabel("Close")
            }
            Picker("Provider", selection: $provider) {
                Text("Claude").tag("claude")
                Text("Codex").tag("codex")
                Text("Antigravity").tag("gemini")
            }.pickerStyle(.segmented).labelsHidden()
            if let result {
                ForEach(result.bars) { bar in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(bar.id).font(.system(size: 13, weight: .medium))
                            Spacer()
                            Text("\(Int((100 - bar.used).rounded()))% remaining").foregroundStyle(DeskStyle.muted)
                        }
                        ProgressView(value: bar.used, total: 100).tint(bar.used >= 90 ? .orange : DeskStyle.accent)
                            .accessibilityLabel(bar.id).accessibilityValue("\(Int(bar.used.rounded())) percent used")
                        HStack {
                            Text("\(Int(bar.used.rounded()))% used")
                            Spacer()
                            if let reset = bar.reset { Text("Resets \(reset.formatted(date: .abbreviated, time: .shortened))") }
                        }.font(.caption).foregroundStyle(DeskStyle.muted)
                    }
                }
            } else if !loading && error.isEmpty { Text("No usage available.").foregroundStyle(DeskStyle.muted) }
            if !error.isEmpty { DeskErrorBanner(message: error, title: "Could not read usage") }
            Spacer(minLength: 0)
        }.padding(24).frame(width: 520).frame(minHeight: 340).background(DeskStyle.background)
            .onAppear { refresh() }
            .onChange(of: provider) { _, _ in refresh() }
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
