import SwiftUI
import AppKit

/// Imported images live alongside workspace storage, independent of temporary previews.
enum NoteAttachments {
    static func importImage(project: Project, path: String, sourceHost: String? = nil, root: URL? = nil) throws -> URL {
        let directory = (root ?? WorkspaceStorage.fileURL.deletingLastPathComponent().appendingPathComponent("NoteAttachments"))
            .appendingPathComponent(project.id.uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension(URL(fileURLWithPath: path).pathExtension.lowercased())
        do {
            var source = project
            if let sourceHost { source.host = sourceHost }
            // This picker explicitly allows any readable image on the chosen machine.
            source.path = "/"
            try FileBrowserIO.copyFile(source, path: path, to: url, limit: 15_000_000)
            let data = try Data(contentsOf: url)
            guard PreviewContent(data: data, extension: url.pathExtension).image != nil else {
                throw ResearchError.message("Choose a supported image file (PNG, JPEG, GIF, TIFF, HEIC, BMP or WebP).")
            }
            return url
        } catch { try? FileManager.default.removeItem(at: url); throw error }
    }
    static func markdown(url: URL, name: String) -> String {
        let label = name.replacingOccurrences(of: "[", with: "").replacingOccurrences(of: "]", with: "").replacingOccurrences(of: "\n", with: " ")
        return "![" + label + "](" + url.absoluteString + ")"
    }
}

enum NoteImageLink {
    static func parse(_ line: String) -> (alt: String, url: URL)? {
        guard line.hasPrefix("!["), let split = line.range(of: "]("), line.hasSuffix(")") else { return nil }
        let alt = String(line[line.index(line.startIndex, offsetBy: 2)..<split.lowerBound])
        let target = String(line[split.upperBound..<line.index(before: line.endIndex)]).trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
        guard let url = URL(string: target), url.isFileURL else { return nil }
        return (alt, url)
    }
}

struct NoteImagePreview: View {
    let url: URL?
    let alt: String
    @State private var content: PreviewContent?
    @State private var loading = true
    @State private var showingDetail = false
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let image = content?.image {
                Button { showingDetail = true } label: {
                    Group {
                        if url?.pathExtension.lowercased() == "gif" { DeskAnimatedImage(image: image).frame(maxHeight: 500) }
                        else { Image(nsImage: image).resizable().scaledToFit().frame(maxHeight: 600) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Click to enlarge and zoom")
                .accessibilityLabel(alt.isEmpty ? "Enlarge note image" : "Enlarge " + alt)
                .accessibilityHint("Opens an image viewer with zoom controls")
                if let url {
                    HStack {
                        Spacer()
                        FileCopyButton(project: Project(name: "Note attachment", path: url.deletingLastPathComponent().path), path: url.path)
                    }
                }
            } else if loading { ProgressView().controlSize(.small) }
            else { Label(alt.isEmpty ? "Image unavailable" : "Image unavailable: " + alt, systemImage: "photo").foregroundStyle(DeskStyle.muted) }
        }
        .accessibilityLabel(alt.isEmpty ? "Note image" : alt)
        .sheet(isPresented: $showingDetail) {
            if let url { NoteImageDetail(url: url, title: alt) }
        }
        .task(id: url) {
            showingDetail = false
            loading = true; content = nil
            let loaded = await Task.detached { () -> PreviewContent? in
                guard let url, url.isFileURL,
                      let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 15_000_000,
                      let data = try? Data(contentsOf: url) else { return nil }
                return PreviewContent(data: data, extension: url.pathExtension.lowercased())
            }.value
            guard !Task.isCancelled else { return }
            content = loaded; loading = false
        }
        .onDisappear { content = nil }
    }
}

/// Load the original only while the detail viewer is open; inline notes keep lightweight previews.
struct NoteImageDetail: View {
    let url: URL
    let title: String
    @Environment(\.dismiss) private var dismiss
    @State private var content: PreviewContent?
    @State private var loading = true

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title.isEmpty ? url.lastPathComponent : title)
                    .font(.headline).lineLimit(1).help(url.path)
                Spacer()
                FileCopyButton(project: Project(name: "Note attachment", path: url.deletingLastPathComponent().path), path: url.path)
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(14)
            Divider()
            if let image = content?.image {
                DeskZoomableImage(image: image, animated: url.pathExtension.lowercased() == "gif")
            } else if loading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Label("Image unavailable", systemImage: "photo")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 700, idealWidth: 960, minHeight: 540, idealHeight: 720)
        .background(DeskStyle.background)
        .task(id: url) {
            loading = true; content = nil
            let loaded = await Task.detached { () -> PreviewContent? in
                guard url.isFileURL,
                      let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 15_000_000,
                      let data = try? Data(contentsOf: url) else { return nil }
                return PreviewContent(data: data, extension: url.pathExtension.lowercased(), fullResolution: true)
            }.value
            guard !Task.isCancelled else { return }
            content = loaded; loading = false
        }
    }
}

@MainActor final class ProjectNote: ObservableObject {
    @Published var text: String
    @Published var comments: [NoteComment] = []
    init(text: String) { self.text = text }
}

struct NotesPane: View {
    let project: Project
    @ObservedObject var model: DeskModel
    @ObservedObject private var note: ProjectNote
    init(project: Project, model: DeskModel) {
        self.project = project
        self.model = model
        self.note = model.note(for: project)
        self._preview = State(initialValue: (UserDefaults(suiteName: WorkspaceStorage.domain) ?? .standard).bool(forKey: "notes.preview." + project.id.uuidString))
    }
    @AppStorage("notesCommentsVisible") private var commentsVisible = true
    @State private var activeComment: UUID?
    @State private var commentJump: NoteCommentJump?
    @State private var preview = false
    @State private var chooseImage = false
    @State private var noteSelection: NSRange?
    @State private var imageInsertion: NoteImageInsertion?
    @State private var linkedPath: String?
    @State private var findRequest: NoteFindRequest?
    @State private var showFind = false
    @State private var showReplace = false
    @State private var query = ""
    @State private var replacement = ""
    @FocusState private var searchFocused: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Spacer(minLength: 0)
                DeskSegmented(selection: $preview, options: [
                    .init(value: false, title: "Edit", symbol: "square.and.pencil"),
                    .init(value: true, title: "Preview", symbol: "eye")
                ], fill: false, iconsOnly: true)
                .accessibilityLabel("Notes mode")
                Button { openFind(replace: false) } label: { Image(systemName: "magnifyingglass") }
                    .keyboardShortcut("f", modifiers: .command)
                    .buttonStyle(DeskButtonStyle(compact: true)).help("Find in notes (⌘F)")
                Button("Replace") { openFind(replace: true) }
                    .keyboardShortcut("f", modifiers: [.command, .option])
                    .hidden().frame(width: 0, height: 0)
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { commentsVisible.toggle() }
                } label: {
                    Label("Comments (\(note.comments.filter { !$0.resolved }.count))", systemImage: "text.bubble")
                }
                .buttonStyle(DeskButtonStyle(compact: true))
                .foregroundStyle(commentsVisible ? DeskStyle.controlTint : DeskStyle.muted)
                .help("Show or hide comments")
                Button("Add image", systemImage: "photo.badge.plus") { chooseImage = true }
                    .labelStyle(.iconOnly).buttonStyle(DeskButtonStyle(compact: true))
                    .help("Add image").accessibilityLabel("Add image")
            }
            if showFind { findBar }
            HStack(alignment: .top, spacing: 18) {
            Group {
            if preview {
                MarkdownPreview(source: note.text, rendersTables: true, linksFilePaths: true, scrollStorageKey: "notes.previewScroll." + project.id.uuidString).equatable()
                    .environment(\.openURL, OpenURLAction { url in
                        guard let path = AgentFileLink.path(url, project: project) else { return .systemAction }
                        linkedPath = path; return .handled
                    })
            } else {
                NotesEditor(text: Binding(get: { note.text }, set: { model.setNote($0, for: project) }), findRequest: findRequest, selection: $noteSelection, insertion: $imageInsertion,
                    scrollStorageKey: "notes.editorScroll." + project.id.uuidString,
                    comments: note.comments, activeComment: activeComment, commentJump: commentJump,
                    addComment: addComment, selectComment: { id in
                        activeComment = id; commentsVisible = true
                    })
                    .accessibilityLabel("Project notes Markdown")
            }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            if commentsVisible {
                NoteCommentsSidebar(comments: $note.comments, activeID: $activeComment, select: { comment in
                    activeComment = comment.id
                    if let range = comment.range {
                        preview = false
                        commentJump = NoteCommentJump(range: range)
                    }
                }, save: { model.saveNoteComments(for: project) }, close: {
                    withAnimation { commentsVisible = false }
                })
                .frame(width: 290)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
            }
        }.padding(20)
            .onDisappear { model.flushNotes() }
            .onChange(of: preview) { _, value in
                (UserDefaults(suiteName: WorkspaceStorage.domain) ?? .standard).set(value, forKey: "notes.preview." + project.id.uuidString)
            }
            .onChange(of: project.id) { _, _ in noteSelection = nil; imageInsertion = nil }
            .sheet(isPresented: Binding(get: { linkedPath != nil }, set: { if !$0 { linkedPath = nil } })) {
                if let linkedPath {
                    VStack {
                        HStack { Spacer(); Button("Close") { self.linkedPath = nil } }
                        AgentFilePreview(project: project, path: linkedPath, openLink: { url in
                            guard let path = AgentFileLink.path(url, project: project) else { return .systemAction }
                            self.linkedPath = path; return .handled
                        }).id(linkedPath)
                    }.padding(16).frame(minWidth: 700, minHeight: 540)
                }
            }
            .sheet(isPresented: $chooseImage) {
                NoteImagePicker(project: project) { url, name in
                    let current = note.text
                    let offset = preview ? (current as NSString).length : (noteSelection?.location ?? (current as NSString).length)
                    imageInsertion = NoteImageInsertion(offset: offset, markdown: NoteAttachments.markdown(url: url, name: name))
                    preview = false
                }
            }
    }

    private func addComment(_ range: NSRange) {
        guard range.length > 0, NSMaxRange(range) <= (note.text as NSString).length else { return }
        let comment = NoteComment(quote: (note.text as NSString).substring(with: range), location: range.location, length: range.length)
        note.comments.append(comment)
        activeComment = comment.id
        commentsVisible = true
        model.saveNoteComments(for: project)
    }

    private var findBar: some View {
        let count = NoteSearch.ranges(in: note.text, query: query).count
        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(DeskStyle.muted)
                TextField("Find in notes", text: $query).textFieldStyle(.plain)
                    .focused($searchFocused).onSubmit { sendFind(.next) }
                    .onChange(of: query) { _, _ in sendFind(.first) }
                Text(query.isEmpty ? "" : count == 1 ? "1 match" : "\(count) matches")
                    .font(DeskTypography.caption).foregroundStyle(DeskStyle.muted)
                Button { sendFind(.previous) } label: { Image(systemName: "chevron.up") }.help("Previous match")
                    .disabled(count == 0)
                Button { sendFind(.next) } label: { Image(systemName: "chevron.down") }.help("Next match")
                    .disabled(count == 0)
                Button { showReplace.toggle() } label: { Image(systemName: "arrow.left.arrow.right") }
                    .foregroundStyle(showReplace ? DeskStyle.controlTint : DeskStyle.muted).help("Show replace")
                Button { showFind = false } label: { Image(systemName: "xmark") }.help("Close find")
            }
            if showReplace {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.left.arrow.right").foregroundStyle(DeskStyle.muted)
                    TextField("Replace with", text: $replacement).textFieldStyle(.plain)
                    Button("Replace") { sendFind(.replace) }.disabled(count == 0)
                    Button("Replace all") { sendFind(.replaceAll) }.disabled(count == 0)
                }
            }
        }
        .font(DeskTypography.control)
        .buttonStyle(DeskButtonStyle(compact: true))
        .padding(10)
        .background(DeskStyle.surface, in: RoundedRectangle(cornerRadius: DeskRadius.card))
        .overlay(RoundedRectangle(cornerRadius: DeskRadius.card).strokeBorder(DeskStyle.edge, lineWidth: 1))
    }
    private func openFind(replace: Bool) {
        preview = false; showFind = true; showReplace = replace
        searchFocused = true
    }
    private func sendFind(_ action: NoteFindRequest.Action) {
        findRequest = NoteFindRequest(action: action, query: query, replacement: replacement)
    }
}


struct NoteFindRequest: Equatable {
    enum Action { case first, next, previous, replace, replaceAll }
    let id = UUID()
    let action: Action
    let query: String
    let replacement: String
}

enum NoteSearch {
    static func ranges(in text: String, query: String) -> [NSRange] {
        guard !query.isEmpty else { return [] }
        let source = text as NSString
        var result: [NSRange] = [], position = 0
        while position < source.length {
            let found = source.range(of: query, options: [.caseInsensitive], range: NSRange(location: position, length: source.length - position))
            guard found.location != NSNotFound, found.length > 0 else { break }
            result.append(found); position = NSMaxRange(found)
        }
        return result
    }
}

struct NoteImageInsertion {
    let id = UUID()
    let offset: Int
    let markdown: String

    func edit(in text: String) -> (range: NSRange, text: String) {
        let source = text as NSString
        let location = max(0, min(offset, source.length))
        let before = source.substring(to: location)
        let after = source.substring(from: location)
        let prefix = before.isEmpty ? "" : before.hasSuffix("\n\n") ? "" : before.hasSuffix("\n") ? "\n" : "\n\n"
        let suffix = after.hasPrefix("\n\n") ? "" : after.hasPrefix("\n") ? "\n" : "\n\n"
        return (NSRange(location: location, length: 0), prefix + markdown + suffix)
    }
}

/// Native text editing preserves selection and undo for the styled find bar.
struct NotesEditor: NSViewRepresentable {
    @Binding var text: String
    let findRequest: NoteFindRequest?
    var selection: Binding<NSRange?> = .constant(nil)
    var insertion: Binding<NoteImageInsertion?> = .constant(nil)

    var scrollStorageKey: String?
    var sourceScrollStorageKey: String?
    var scrollDefaults: UserDefaults = UserDefaults(suiteName: WorkspaceStorage.domain) ?? .standard
    var isEditable = true
    var showsLineNumbers = false
    var accessibilityLabel = "Project notes Markdown"
    var citationKeys: [String] = []
    var comments: [NoteComment] = []
    var activeComment: UUID?
    var commentJump: NoteCommentJump?
    var addComment: (NSRange) -> Void = { _ in }
    var selectComment: (UUID) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = CommentTextView.scrollableTextView()
        guard let editor = scroll.documentView as? NSTextView else { return scroll }
        scroll.drawsBackground = false
        editor.drawsBackground = false
        editor.isRichText = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.allowsUndo = true
        editor.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        editor.textColor = .textColor
        editor.textContainerInset = NSSize(width: 5, height: 7)
        editor.string = text
        editor.delegate = context.coordinator
        if showsLineNumbers {
            scroll.wantsLayer = true
            scroll.layer?.masksToBounds = true
            scroll.verticalRulerView = SourceLineNumberRuler(scrollView: scroll, editor: editor)
            scroll.hasVerticalRuler = true
            scroll.rulersVisible = true
        }
        if let editor = editor as? CommentTextView {
            editor.addComment = { range in context.coordinator.parent.addComment(range) }
            editor.openComment = { id in context.coordinator.parent.selectComment(id) }
        }
        context.coordinator.scrollState = scrollStorageKey.map { NoteEditorScrollState(scroll: scroll, key: $0, defaults: scrollDefaults) }
        context.coordinator.sourcePosition = sourceScrollStorageKey.map { SourceEditorPosition(scroll: scroll, editor: editor, key: $0, defaults: scrollDefaults) }
        editor.setAccessibilityLabel(accessibilityLabel)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        guard let editor = scroll.documentView as? NSTextView else { return }
        editor.isEditable = isEditable
        editor.setAccessibilityLabel(accessibilityLabel)
        if editor.string != text { editor.string = text; coordinator.sourcePosition?.textChanged() }
        (scroll.verticalRulerView as? SourceLineNumberRuler)?.refresh()
        if let editor = editor as? CommentTextView { editor.comments = comments; editor.citationCompletion = !citationKeys.isEmpty }
        editor.layoutManager?.removeTemporaryAttribute(.backgroundColor, forCharacterRange: NSRange(location: 0, length: (text as NSString).length))
        for comment in comments where !comment.resolved {
            if let range = comment.range, NSMaxRange(range) <= (text as NSString).length {
                editor.layoutManager?.addTemporaryAttribute(.backgroundColor, value: NSColor.systemOrange.withAlphaComponent(comment.id == activeComment ? 0.32 : 0.14), forCharacterRange: range)
            }
        }
        if let jump = commentJump, coordinator.lastJump != jump.id {
            coordinator.lastJump = jump.id
            if NSMaxRange(jump.range) <= (text as NSString).length {
                editor.setSelectedRange(jump.range)
                editor.scrollRangeToVisible(jump.range)
            }
        }
        if let insertion = insertion.wrappedValue, coordinator.lastInsertion != insertion.id {
            coordinator.lastInsertion = insertion.id
            DispatchQueue.main.async { [weak editor] in
                guard let editor else { return }
                let edit = insertion.edit(in: editor.string)
                editor.insertText(edit.text, replacementRange: edit.range)
                editor.window?.makeFirstResponder(editor)
                editor.scrollRangeToVisible(editor.selectedRange())
                if coordinator.parent.insertion.wrappedValue?.id == insertion.id { coordinator.parent.insertion.wrappedValue = nil }
            }
        }
        if let request = findRequest, coordinator.lastRequest != request.id {
            coordinator.lastRequest = request.id
            DispatchQueue.main.async { [weak editor] in
                guard let editor, editor.window != nil else { return }
                coordinator.perform(request, in: editor)
            }
        }
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) { coordinator.sourcePosition?.save() }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var scrollState: NoteEditorScrollState?
        var sourcePosition: SourceEditorPosition?
        var parent: NotesEditor
        var lastJump: UUID?
        var lastRequest: UUID?
        var lastInsertion: UUID?
        private var offeringCompletion = false
        init(_ parent: NotesEditor) { self.parent = parent }
        @MainActor func perform(_ request: NoteFindRequest, in editor: NSTextView) {
            var ranges = NoteSearch.ranges(in: editor.string, query: request.query)
            guard !ranges.isEmpty else { return }
            let selected = editor.selectedRange()
            switch request.action {
            case .replaceAll:
                let source = editor.string as NSString
                let mutable = NSMutableString(string: editor.string)
                for range in ranges.reversed() { mutable.replaceCharacters(in: range, with: request.replacement) }
                let full = NSRange(location: 0, length: source.length)
                if editor.shouldChangeText(in: full, replacementString: mutable as String) {
                    editor.textStorage?.replaceCharacters(in: full, with: mutable as String); editor.didChangeText()
                }
                return
            case .replace:
                if ranges.contains(selected), editor.shouldChangeText(in: selected, replacementString: request.replacement) {
                    editor.textStorage?.replaceCharacters(in: selected, with: request.replacement); editor.didChangeText()
                    ranges = NoteSearch.ranges(in: editor.string, query: request.query)
                    guard !ranges.isEmpty else { return }
                }
            default: break
            }
            let target: NSRange
            switch request.action {
            case .first: target = ranges[0]
            case .previous: target = ranges.last(where: { $0.location < selected.location }) ?? ranges.last!
            default: target = ranges.first(where: { $0.location >= NSMaxRange(selected) }) ?? ranges[0]
            }
            editor.setSelectedRange(target); editor.scrollRangeToVisible(target)
        }
        func textViewDidChangeSelection(_ notification: Notification) {
            guard let editor = notification.object as? NSTextView, editor.window?.firstResponder === editor else { return }
            let range = editor.selectedRange()
            DispatchQueue.main.async { [weak self] in self?.parent.selection.wrappedValue = range }
        }
        func textView(_ textView: NSTextView, completions words: [String], forPartialWordRange charRange: NSRange, indexOfSelectedItem index: UnsafeMutablePointer<Int>?) -> [String] {
            guard !parent.citationKeys.isEmpty,
                  TeXCitations.completionRange(in: textView.string, caret: textView.selectedRange().location) != nil else { return words }
            let prefix = (textView.string as NSString).substring(with: charRange)
            index?.pointee = 0
            return parent.citationKeys.filter { $0.lowercased().hasPrefix(prefix.lowercased()) }
        }
        func textDidChange(_ notification: Notification) {
            guard let editor = notification.object as? NSTextView, parent.text != editor.string else { return }
            parent.text = editor.string
            sourcePosition?.textChanged()
            if !offeringCompletion, !parent.citationKeys.isEmpty,
               TeXCitations.completionRange(in: editor.string, caret: editor.selectedRange().location) != nil {
                let value = editor.string, caret = editor.selectedRange()
                DispatchQueue.main.async { [weak self, weak editor] in
                    guard let self, let editor, editor.window?.firstResponder === editor,
                          editor.string == value, editor.selectedRange() == caret else { return }
                    self.offeringCompletion = true
                    editor.complete(nil)
                    self.offeringCompletion = false
                }
            }
        }
    }
}

struct NoteImagePicker: View {
    let project: Project
    let insert: (URL, String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var useMacBook = false
    private var sourceHost: String { useMacBook ? "" : project.host }
    @State private var busy = false
    @State private var error = ""
    var body: some View {
        VStack(spacing: 0) {
            if !error.isEmpty {
                DeskErrorBanner(message: error, title: "Could not add image", onDismiss: { error = "" }).padding(12)
            }
            DeskFilePicker(title: "Add image", host: sourceHost, initialPath: useMacBook ? NSHomeDirectory() : project.path,
                extensions: ["png", "jpg", "jpeg", "gif", "tiff", "tif", "bmp", "heic", "webp"],
                prompt: "Insert image",
                locations: project.isRemote ? [project.host, "This MacBook"] : [],
                selectedLocation: useMacBook ? "This MacBook" : project.host,
                selectLocation: project.isRemote ? { useMacBook = $0 == "This MacBook" } : nil,
                choose: { urls in
                    guard let url = urls.first else { return }
                    let host = sourceHost
                    busy = true; error = ""
                    Task {
                        let result = await Task.detached { Result { try NoteAttachments.importImage(project: project, path: url.path, sourceHost: host) } }.value
                        busy = false
                        switch result {
                        case .success(let imported): insert(imported, url.lastPathComponent); dismiss()
                        case .failure(let failure): error = failure.localizedDescription
                        }
                    }
                }, cancel: { dismiss() })
                .id(sourceHost)
                .disabled(busy)
                .overlay { if busy { ProgressView("Importing image…").padding(24).background(DeskStyle.surface, in: RoundedRectangle(cornerRadius: DeskRadius.card)) } }
        }.background(DeskStyle.background).interactiveDismissDisabled(busy)
    }
}

/// Save continuously so quitting or sleeping does not depend on view disappearance.
@MainActor final class NoteEditorScrollState {
    private var observer: NSObjectProtocol?
    private let defaults: UserDefaults
    init(scroll: NSScrollView, key: String, defaults: UserDefaults = UserDefaults(suiteName: WorkspaceStorage.domain) ?? .standard) {
        self.defaults = defaults
        let offset = defaults.double(forKey: key)
        DispatchQueue.main.async { [weak self, weak scroll] in
            guard let self, let scroll else { return }
            scroll.layoutSubtreeIfNeeded()
            if let editor = scroll.documentView as? NSTextView, let container = editor.textContainer {
                editor.layoutManager?.ensureLayout(for: container)
            }
            let maximum = max(0, (scroll.documentView?.bounds.height ?? 0) - scroll.contentView.bounds.height)
            scroll.contentView.scroll(to: NSPoint(x: 0, y: min(maximum, max(0, offset))))
            scroll.reflectScrolledClipView(scroll.contentView)
            scroll.contentView.postsBoundsChangedNotifications = true
            self.observer = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main) { [weak self, weak scroll] _ in
                MainActor.assumeIsolated {
                    guard let self, let scroll else { return }
                    self.defaults.set(Double(max(0, scroll.contentView.bounds.minY)), forKey: key)
                }
            }
        }
    }
    isolated deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }
}
