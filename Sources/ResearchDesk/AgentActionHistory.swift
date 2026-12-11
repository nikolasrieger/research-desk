import SwiftUI

struct AgentActivityPresentation {
    let title: String
    let detail: String?
    let symbol: String
    init(_ text: String) {
        let first = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        let parts = first.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        let name = parts.first ?? first
        let known: (String, String)?
        switch name.lowercased() {
        case "bash", "shell", "commandexecution": known = ("Run command", "terminal")
        case "read", "readfile", "read_file": known = ("Read file", "doc.text")
        case "edit", "write", "filechange", "apply_patch": known = ("Edit files", "square.and.pencil")
        case "glob", "grep", "search": known = ("Search files", "magnifyingglass")
        case "websearch", "web_search", "webfetch": known = ("Search web", "globe")
        case "mcptoolcall", "dynamictoolcall": known = ("Tool call", "wrench.and.screwdriver")
        default: known = nil
        }
        title = known?.0 ?? first
        detail = known != nil && parts.count > 1 && !parts[1].isEmpty ? parts[1] : nil
        symbol = known?.1 ?? "circle.dotted"
    }
}

struct AgentProgressHeader: View {
    let status: String
    let running: Bool
    let needsAttention: Bool
    let stop: () -> Void
    var body: some View {
        let activity = AgentActivityPresentation(status)
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 5) {
                Text(activity.title).font(.system(size: 12, weight: .medium))
                    .foregroundStyle(needsAttention ? Color.orange.opacity(0.85) : DeskStyle.accent)
                    .lineLimit(3)
                if let detail = activity.detail {
                    Text(detail).font(DeskTypography.codeSmall).foregroundStyle(DeskStyle.muted).lineLimit(2)
                }
            }.textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            if running {
                Button(action: stop) {
                    Image(systemName: "stop.fill").font(.system(size: 8)).frame(width: 22, height: 22).contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(DeskStyle.muted)
                    .help("Stop request").accessibilityLabel("Stop request")
            }
        }.padding(12)
            .background(Color.white.opacity(0.025), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.065), lineWidth: 0.5) }
    }
}

struct AgentActionHistory: View {
    let actions: [String]
    @Binding var expanded: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var visible: [Int] { Array(actions.indices.reversed().prefix(expanded ? actions.count : 5)) }

    var body: some View {
        let indices = visible
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 7) {
                Text("Activity").font(.system(size: 11, weight: .semibold)).foregroundStyle(DeskStyle.accent)
                Text(actions.count.formatted()).font(.system(size: 10, design: .rounded)).monospacedDigit().foregroundStyle(DeskStyle.muted)
                Spacer(minLength: 4)
                if actions.count > 5 {
                    Button {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) { expanded.toggle() }
                    } label: {
                        HStack(spacing: 4) {
                            Text(expanded ? "Recent" : "All")
                            Image(systemName: "chevron.down").font(.system(size: 7, weight: .semibold))
                                .rotationEffect(.degrees(expanded ? 180 : 0))
                        }.font(.system(size: 10)).contentShape(Rectangle())
                    }.buttonStyle(.plain).foregroundStyle(DeskStyle.muted)
                        .help(expanded ? "Show recent actions" : "Show all actions")
                        .accessibilityLabel(expanded ? "Show recent actions" : "Show all \(actions.count) actions")
                }
            }
            LazyVStack(spacing: 0) {
                ForEach(indices, id: \.self) { index in
                    AgentActionRow(text: actions[index], number: index + 1, latest: index == actions.count - 1, last: index == indices.last).equatable()
                }
            }
        }.padding(.horizontal, 6).padding(.top, 6)
    }
}

private struct AgentActionRow: View, Equatable {
    let text: String
    let number: Int
    let latest: Bool
    let last: Bool
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.text == rhs.text && lhs.number == rhs.number && lhs.latest == rhs.latest && lhs.last == rhs.last
    }
    var body: some View {
        let activity = AgentActivityPresentation(text)
        HStack(alignment: .top, spacing: 10) {
            VStack(spacing: 5) {
                Image(systemName: activity.symbol).font(.system(size: 11, weight: .medium))
                    .foregroundStyle(latest ? DeskStyle.accent : DeskStyle.muted)
                    .frame(width: 26, height: 26)
                    .background(Color.white.opacity(latest ? 0.065 : 0.025), in: RoundedRectangle(cornerRadius: 8))
                if !last { Rectangle().fill(Color.white.opacity(0.07)).frame(width: 1).frame(minHeight: 12, maxHeight: .infinity) }
            }.frame(width: 26)
            VStack(alignment: .leading, spacing: 5) {
                Text(activity.title).font(.system(size: 11.5, weight: latest ? .medium : .regular))
                    .foregroundStyle(DeskStyle.accent).lineLimit(2)
                if let detail = activity.detail {
                    Text(detail).font(.system(size: 10, design: .monospaced)).foregroundStyle(DeskStyle.muted).lineLimit(2)
                }
            }
            .textSelection(.enabled).multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 4).padding(.bottom, last ? 4 : 18)
        }.fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Action \(number): \(activity.title)" + (activity.detail.map { ": " + $0 } ?? ""))
    }
}
