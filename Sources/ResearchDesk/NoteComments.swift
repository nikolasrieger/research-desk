import SwiftUI
import AppKit

struct NoteComment: Identifiable, Codable, Equatable {
    var id = UUID()
    var quote: String
    var location: Int?
    var length: Int
    var body = ""
    var resolved = false
    var created = Date()

    var range: NSRange? { location.map { NSRange(location: $0, length: length) } }

    /// Keep offsets in UTF-16, matching NSTextView. An edited quote is retained as context.
    static func rebase(_ comments: [Self], from old: String, to new: String) -> [Self] {
        let a = Array(old.utf16), b = Array(new.utf16)
        var prefix = 0
        while prefix < min(a.count, b.count), a[prefix] == b[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < min(a.count, b.count) - prefix, a[a.count - suffix - 1] == b[b.count - suffix - 1] { suffix += 1 }
        let end = a.count - suffix, delta = b.count - a.count
        return comments.map { comment in
            var result = comment
            guard let range = comment.range else { return result }
            if end <= range.location { result.location = range.location + delta }
            else if prefix < NSMaxRange(range) { result.location = nil }
            return result
        }
    }
}

struct NoteCommentJump {
    let id = UUID()
    let range: NSRange
}

final class CommentTextView: NSTextView {
    var citationCompletion = false
    override var rangeForUserCompletion: NSRange {
        if citationCompletion, let range = TeXCitations.completionRange(in: string, caret: selectedRange().location) { return range }
        return super.rangeForUserCompletion
    }
    var addComment: ((NSRange) -> Void)?
    var openComment: ((UUID) -> Void)?
    var comments: [NoteComment] = []
    private var chatPopover: NSPopover?
    override func menu(for event: NSEvent) -> NSMenu? {
        let selection = selectedRange()
        let menu = super.menu(for: event) ?? NSMenu()
        let item = NSMenuItem(title: "Add Comment", action: #selector(createComment), keyEquivalent: "")
        item.target = self
        item.isEnabled = selection.length > 0
        item.representedObject = NSValue(range: selection)
        menu.insertItem(.separator(), at: 0)
        menu.insertItem(item, at: 0)
        let chat = NSMenuItem(title: "Chat", action: #selector(chatWithSelection), keyEquivalent: "")
        chat.target = self
        chat.isEnabled = selection.length > 0
        chat.representedObject = NSValue(range: selection)
        menu.insertItem(chat, at: 0)
        return menu
    }
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(createComment) || item.action == #selector(chatWithSelection) { return selectedRange().length > 0 }
        return super.validateUserInterfaceItem(item)
    }
    @objc private func createComment(_ sender: NSMenuItem) {
        let range = (sender.representedObject as? NSValue)?.rangeValue ?? selectedRange()
        if range.length > 0 { addComment?(range) }
    }
    @objc private func chatWithSelection(_ sender: NSMenuItem) {
        let range = (sender.representedObject as? NSValue)?.rangeValue ?? selectedRange()
        guard range.length > 0, range.location != NSNotFound, NSMaxRange(range) <= (string as NSString).length,
              let window else { return }
        let quote = (string as NSString).substring(with: range)
        chatPopover?.performClose(nil)
        let popover = NSPopover()
        popover.behavior = .transient
        let controller = NSHostingController(rootView: NoteQuickChatView(quote: quote, close: { [weak popover] in
            popover?.performClose(nil)
        }))
        controller.sizingOptions = [.preferredContentSize]
        popover.contentViewController = controller
        let screenRect = firstRect(forCharacterRange: range, actualRange: nil)
        let anchor = convert(window.convertFromScreen(screenRect), from: nil).intersection(visibleRect)
        chatPopover = popover
        popover.show(relativeTo: anchor.isEmpty ? NSRect(x: visibleRect.midX, y: visibleRect.midY, width: 1, height: 1) : anchor,
                     of: self, preferredEdge: .maxY)
    }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { chatPopover?.performClose(nil); chatPopover = nil }
        super.viewWillMove(toWindow: newWindow)
    }
    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        let selected = selectedRange()
        if selected.length == 0, let comment = comments.first(where: { !$0.resolved && $0.range.map { NSLocationInRange(selected.location, $0) } == true }) {
            openComment?(comment.id)
        }
    }
}

struct NoteCommentsSidebar: View {
    @Binding var comments: [NoteComment]
    @Binding var activeID: UUID?
    let select: (NoteComment) -> Void
    let save: () -> Void
    let close: () -> Void
    @State private var showResolved = false
    @FocusState private var focusedID: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "text.bubble.fill").foregroundStyle(DeskStyle.highlight)
                Text("Comments").font(.system(size: 14, weight: .semibold))
                Text("\(comments.filter { !$0.resolved }.count)")
                    .font(.system(size: 11, weight: .semibold)).padding(.horizontal, 7).padding(.vertical, 3)
                    .background(DeskStyle.highlight.opacity(0.12), in: Capsule())
                Spacer()
                Button(action: close) { Image(systemName: "sidebar.right") }
                    .buttonStyle(.plain).foregroundStyle(DeskStyle.muted).help("Hide comments")
            }.padding(16)
            Divider().opacity(0.5)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if comments.filter({ showResolved || !$0.resolved }).isEmpty {
                            VStack(alignment: .leading, spacing: 12) {
                                Image(systemName: "quote.bubble").font(.system(size: 28, weight: .light)).foregroundStyle(DeskStyle.highlight)
                                Text("Room for a thought.").font(.system(size: 16, weight: .medium))
                                Text("Select a passage in Edit mode, then right-click to add a comment.")
                                    .font(.system(size: 12)).foregroundStyle(DeskStyle.muted).lineSpacing(4)
                            }.padding(12).padding(.top, 20)
                        }
                        ForEach($comments) { $comment in
                            if showResolved || !comment.resolved {
                                card($comment).id(comment.id)
                            }
                        }
                    }.padding(12)
                }
                .onChange(of: activeID) { _, id in
                    if let id {
                        if comments.first(where: { $0.id == id })?.resolved == true { showResolved = true }
                        withAnimation { proxy.scrollTo(id, anchor: .center) }
                        if comments.first(where: { $0.id == id })?.body.isEmpty == true { focusedID = id }
                    }
                }
            }
            Divider().opacity(0.5)
            Toggle("Show resolved", isOn: $showResolved)
                .toggleStyle(.switch).controlSize(.mini)
                .font(.system(size: 11)).foregroundStyle(DeskStyle.muted).padding(14)
        }
        .background(DeskStyle.surface.opacity(0.75), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(DeskStyle.edge, lineWidth: 1))
        .onAppear {
            if comments.first(where: { $0.id == activeID })?.body.isEmpty == true { focusedID = activeID }
        }
        .onChange(of: comments) { _, _ in save() }
    }

    private func card(_ binding: Binding<NoteComment>) -> some View {
        let comment = binding.wrappedValue
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(comment.created, style: .date).font(.system(size: 10, weight: .medium)).foregroundStyle(DeskStyle.muted)
                Spacer()
                Button {
                    binding.wrappedValue.resolved.toggle()
                } label: { Image(systemName: comment.resolved ? "checkmark.circle.fill" : "checkmark.circle") }
                    .help(comment.resolved ? "Reopen comment" : "Resolve comment")
                    .accessibilityLabel(comment.resolved ? "Reopen comment" : "Resolve comment")
                Menu {
                    Button("Delete comment", role: .destructive) { comments.removeAll { $0.id == comment.id } }
                } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton).frame(width: 18)
            }.buttonStyle(.plain)
            Button { select(comment) } label: {
                HStack(alignment: .top, spacing: 9) {
                    RoundedRectangle(cornerRadius: 2).fill(Color.orange.opacity(0.7)).frame(width: 3)
                    Text(comment.quote).font(.system(size: 12)).foregroundStyle(DeskStyle.muted)
                        .lineLimit(3).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                }.fixedSize(horizontal: false, vertical: true)
            }.buttonStyle(.plain).help("Jump to passage")
            if comment.location == nil {
                Label("Passage edited or removed", systemImage: "link.badge.plus")
                    .font(.system(size: 10)).foregroundStyle(DeskStyle.muted)
            }
            TextField("Leave a thought…", text: binding.body, axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: 13)).lineSpacing(3)
                .lineLimit(2...12).focused($focusedID, equals: comment.id)
        }
        .padding(14)
        .background(DeskStyle.background, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(activeID == comment.id ? DeskStyle.highlight.opacity(0.65) : DeskStyle.edge, lineWidth: 1))
        .shadow(color: .black.opacity(activeID == comment.id ? 0.06 : 0.02), radius: 8, y: 3)
    }
}
