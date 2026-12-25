import SwiftUI
import AppKit

struct ConversationReadingState {
    var replyIDs: [UUID] = []
    var followsTail = true
    var firstUnread: UUID?
    var activeReply: UUID?

    var unreadCount: Int {
        guard let firstUnread, let index = replyIDs.firstIndex(of: firstUnread) else { return 0 }
        return replyIDs.count - index
    }

    mutating func update(_ ids: [UUID]) -> Bool {
        guard ids != replyIDs else { return false }
        let appended = !replyIDs.isEmpty && ids.starts(with: replyIDs)
        if !appended {
            followsTail = true
            firstUnread = nil
        } else if !followsTail && firstUnread == nil {
            firstUnread = ids[replyIDs.count]
        }
        replyIDs = ids
        return followsTail
    }

    mutating func reachedTail() {
        followsTail = true
        firstUnread = nil
    }
}

private struct ConversationFrames: PreferenceKey {
    static let defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

struct ContinuousConversationView: View {
    @ObservedObject var session: BriefAgentModel
    @State private var reading = ConversationReadingState()
    @State private var frames: [UUID: CGRect] = [:]
    @State private var measuredHeights: [UUID: CGFloat] = [:]
    private static let contentID = UUID(uuidString: "D8A13E5D-490B-4914-8DE5-40E0C185A1A1")!
    @State private var restoring = true
    @State private var markedRead = false
    private let tail = "conversation-tail"

    var body: some View {
        GeometryReader { viewport in
            ScrollViewReader { proxy in
                HStack(spacing: 0) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(session.replies) { reply in
                                VStack(alignment: .leading, spacing: 0) {
                                    if reading.firstUnread == reply.id {
                                        HStack(spacing: 10) {
                                            Rectangle().frame(height: 1)
                                            Text("New replies").font(.caption).fixedSize()
                                            Rectangle().frame(height: 1)
                                        }.foregroundStyle(DeskStyle.accent).padding(.horizontal, 32).padding(.vertical, 16)
                                    }
                                    turn(reply)
                                }
                                .id(reply.id)
                                .background(GeometryReader { geometry in
                                    Color.clear.preference(key: ConversationFrames.self,
                                                           value: [reply.id: geometry.frame(in: .named("conversation"))])
                                })
                            }
                            Color.clear.frame(height: 1).id(tail)
                        }
                        .background(GeometryReader { geometry in
                            Color.clear.preference(key: ConversationFrames.self, value: [Self.contentID: geometry.frame(in: .named("conversation"))])
                        })
                    }
                    .coordinateSpace(name: "conversation")
                    .onPreferenceChange(ConversationFrames.self) { newFrames in
                        frames = newFrames
                        for (id, frame) in newFrames where id != Self.contentID { measuredHeights[id] = frame.height }
                        let ids = session.replies.map(\.id)
                        if reading.replyIDs != ids {
                            if reading.update(ids) { jumpToTail(proxy) }
                            return
                        }
                        guard !restoring else { return }
                        if let last = ids.last, let frame = newFrames[last] {
                            let atTail = frame.maxY <= viewport.size.height + 48
                            if atTail {
                                reading.reachedTail()
                                markRead()
                            } else {
                                reading.followsTail = false
                            }
                        } else if let content = newFrames[Self.contentID], content.maxY > viewport.size.height + 48 {
                            reading.followsTail = false
                        }
                        if let visible = session.replies.first(where: { (newFrames[$0.id]?.maxY ?? -1) > 50 }) {
                            reading.activeReply = visible.id
                            if let index = ids.firstIndex(of: visible.id), session.index != index { session.index = index }
                        }
                    }
                    minimap(proxy: proxy)
                }
                .overlay(alignment: .bottom) {
                    if !reading.followsTail {
                        Button {
                            if let unread = reading.firstUnread {
                                proxy.scrollTo(unread, anchor: .top)
                            } else { jumpToTail(proxy) }
                        } label: {
                            Label(reading.unreadCount > 0 ? "\(reading.unreadCount) new \(reading.unreadCount == 1 ? "reply" : "replies")" : "Back to latest", systemImage: "arrow.down")
                                .font(.caption.weight(.medium)).padding(.horizontal, 14).padding(.vertical, 8)
                        }
                        .buttonStyle(.plain).background(.regularMaterial, in: Capsule())
                        .overlay(Capsule().strokeBorder(DeskStyle.edge)).padding(.bottom, 12)
                    }
                }
                .onAppear {
                    reading = session.conversationReading
                    let follow = reading.update(session.replies.map(\.id))
                    DispatchQueue.main.async {
                        if follow { jumpToTail(proxy) }
                        else if let active = reading.activeReply { proxy.scrollTo(active, anchor: .top); restoring = false }
                        else { restoring = false }
                    }
                }
                .onDisappear { session.conversationReading = reading }
                .onChange(of: session.running) { _, running in
                    if running { jumpToTail(proxy) }
                }
                .onChange(of: session.hasUnreadReply) { _, unread in
                    if unread && reading.followsTail { markRead() }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    if reading.followsTail { markRead() }
                }
            }
        }
    }

    private func turn(_ reply: BriefReply) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            let instruction = ConversationDisplay.instruction(reply.instruction)
            if !instruction.isEmpty {
                Group {
                    if ConversationDisplay.isBackgroundUpdate(reply.instruction) {
                        Label(instruction, systemImage: "bell").font(DeskTypography.caption).foregroundStyle(DeskStyle.muted)
                    } else {
                        Text(instruction).font(DeskTypography.body).foregroundStyle(DeskStyle.accent).textSelection(.enabled)
                    }
                }.padding(.horizontal, 32).padding(.top, 24).padding(.bottom, 8)
            }
            HStack {
                Text(reply.provider.map { GeminiACP.agentLabel($0) } ?? session.agentName)
                    .font(.caption.weight(.medium)).foregroundStyle(DeskStyle.muted)
                if reply.incomplete {
                    Label("Interrupted", systemImage: "pause.circle").font(.caption).foregroundStyle(.orange)
                }
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(reply.markdown, forType: .string)
                } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(.plain).foregroundStyle(DeskStyle.muted)
                    .help("Copy response as Markdown").accessibilityLabel("Copy response")
            }.padding(.horizontal, 32).padding(.top, 20)
            MarkdownPreview(source: reply.markdown, rendersTables: true, linksFilePaths: true, scrollsVertically: false).equatable()
            Divider().padding(.horizontal, 32)
        }
    }

    private func minimap(proxy: ScrollViewProxy) -> some View {
        GeometryReader { geometry in
            let top = frames[Self.contentID]?.minY ?? 0
            let bottom = frames[Self.contentID]?.maxY ?? geometry.size.height
            let estimatedPositions = minimapPositions
            let total = max(1, bottom - top)
            let track = max(1, geometry.size.height - 32)
            let viewportHeight = min(track, max(8, geometry.size.height / total * track))
            ZStack(alignment: .top) {
                RoundedRectangle(cornerRadius: 5)
                    .fill(DeskStyle.accent.opacity(0.08))
                    .frame(width: 22, height: viewportHeight)
                    .offset(y: 16 + min(track - viewportHeight, max(0, -top / total * track)))
                ForEach(Array(session.replies.enumerated()), id: \.element.id) { index, reply in
                    let visible = frames[reply.id].map { $0.maxY > 0 && $0.minY < geometry.size.height } ?? false
                    let position = frames[reply.id].map { ($0.minY - top) / total } ?? estimatedPositions[reply.id] ?? 0
                    let unread = reading.firstUnread.flatMap { reading.replyIDs.firstIndex(of: $0) }.map { index >= $0 } ?? false
                    Button { proxy.scrollTo(reply.id, anchor: .top) } label: {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(unread ? Color.orange : visible ? DeskStyle.accent : DeskStyle.muted.opacity(0.35))
                            .frame(width: visible ? 14 : 8, height: 3)
                            .frame(width: 24, height: 12)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(ConversationDisplay.instruction(reply.instruction).isEmpty ? "Reply \(index + 1)" : String(ConversationDisplay.instruction(reply.instruction).prefix(160)))
                    .accessibilityLabel("Reply \(index + 1): \(ConversationDisplay.instruction(reply.instruction).prefix(160))")
                    .offset(y: 10 + position * track)
                }
            }.frame(maxWidth: .infinity)

        }.frame(width: 28).accessibilityElement(children: .contain).accessibilityLabel("Conversation minimap")
    }

    private var minimapPositions: [UUID: CGFloat] {
        let average = measuredHeights.isEmpty ? 400 : measuredHeights.values.reduce(0, +) / CGFloat(measuredHeights.count)
        let total = max(1, session.replies.reduce(CGFloat.zero) { $0 + (measuredHeights[$1.id] ?? average) })
        var offset: CGFloat = 0
        var positions: [UUID: CGFloat] = [:]
        for reply in session.replies {
            positions[reply.id] = offset / total
            offset += measuredHeights[reply.id] ?? average
        }
        return positions
    }

    private func jumpToTail(_ proxy: ScrollViewProxy) {
        restoring = true
        reading.reachedTail()
        DispatchQueue.main.async {
            proxy.scrollTo(tail, anchor: .bottom)
            DispatchQueue.main.async { restoring = false; markRead() }
        }
    }

    private func markRead() {
        guard NSApp.isActive, !session.replies.isEmpty, session.hasUnreadReply || !markedRead else { return }
        markedRead = true
        session.index = session.replies.count - 1
        session.markLatestRead()
    }
}
