import SwiftUI

struct AgentContextBar: View {
    let usage: ChatContextUsage
    let compacting: Bool
    let canCompact: Bool
    let canStartNew: Bool
    let compact: () -> Void
    let startNew: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var fraction: Double {
        min(1, max(0, Double(usage.tokens ?? 0) / Double(max(1, usage.limit ?? usage.warningThreshold))))
    }
    private var tint: Color {
        if usage.isLarge { return fraction >= 0.95 && usage.limit != nil ? .red : .orange }
        return DeskStyle.muted
    }
    private var countLabel: String {
        guard let tokens = usage.tokens else { return usage.compacted ? "Compacted" : "—" }
        let count = tokens.formatted(.number.notation(.compactName))
        return count + (usage.limit.map { " / " + $0.formatted(.number.notation(.compactName)) } ?? "")
    }
    var body: some View {
        HStack(spacing: 10) {
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.06))
                    Capsule().fill(tint.opacity(0.75))
                        .frame(width: geometry.size.width * fraction)
                }
            }.frame(minWidth: 40).frame(height: 3)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: fraction)
                .accessibilityElement(children: .ignore).accessibilityLabel(usage.label)
                .help(usage.label + (usage.limit == nil ? " · Meter uses the 150,000-token warning threshold until the agent reports its window." : ""))
            Text(countLabel).font(.system(size: 10, design: .monospaced)).monospacedDigit()
                .foregroundStyle(usage.isLarge ? tint : DeskStyle.muted).lineLimit(1).fixedSize()
                .help(usage.label)
            HStack(spacing: 2) {
                Button(action: compact) {
                    Group {
                        if compacting { ProgressView().controlSize(.mini) }
                        else { Image(systemName: "arrow.down.right.and.arrow.up.left") }
                    }.frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .disabled(!canCompact).opacity(canCompact || compacting ? 1 : 0.35)
                .help(compacting ? "Compacting context…" : "Compact context")
                .accessibilityLabel(compacting ? "Compacting context" : "Compact context")
                Button(action: startNew) {
                    Image(systemName: "square.and.pencil").frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .disabled(!canStartNew).opacity(canStartNew ? 1 : 0.35)
                .help("Start a new chat").accessibilityLabel("Start a new chat")
            }.buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(DeskStyle.muted)
        }.padding(.vertical, 2)
    }
}
