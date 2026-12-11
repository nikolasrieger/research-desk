import SwiftUI

struct ResearchPaper: Codable, Identifiable, Sendable {
    let id: String
    var title: String
    var authors: [String]
    var abstract: String
    var year: String
    var category: String
    var tags: [String] = []
    var sourceURL: String? = nil
    var url: URL { sourceURL.flatMap(URL.init(string:)) ?? URL(string: "https://arxiv.org/abs/\(id)")! }
    var pdfURL: URL { sourceURL == nil ? URL(string: "https://arxiv.org/pdf/\(id)")! : url }
    var bibtex: String {
        if sourceURL != nil {
            let key = "paper" + String(id.filter { $0.isLetter || $0.isNumber }.prefix(32))
            return "@misc{\(key),\n  title = {{\(Self.bibEscape(title))}},\n  url = {\(url.absoluteString)}\n}"
        }
        let key = "arxiv" + id.filter { $0.isLetter || $0.isNumber }
        return """
        @misc{\(key),
          title = {{\(Self.bibEscape(title))}},
          author = {\(authors.map(Self.bibEscape).joined(separator: " and "))},
          year = {\(year)},
          eprint = {\(id)},
          archivePrefix = {arXiv},
          primaryClass = {\(Self.bibEscape(category))},
          url = {\(url.absoluteString)}
        }
        """
    }
    static func bibEscape(_ value: String) -> String {
        value.map { c in
            switch c {
            case "\\": return "\\textbackslash{}"
            case "{", "}", "&", "%", "$", "#", "_": return "\\" + String(c)
            case "~": return "\\textasciitilde{}"
            case "^": return "\\textasciicircum{}"
            default: return String(c)
            }
        }.joined()
    }
}

enum ResearchError: LocalizedError {
    case message(String)
    var errorDescription: String? { switch self { case .message(let text): return text } }
}

enum ArxivID {
    static func parse(_ input: String) -> String? {
        var value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.lowercased().hasPrefix("arxiv:") { value = String(value.dropFirst(6)) }
        if value.contains("://") {
            guard let url = URL(string: value), ["arxiv.org", "www.arxiv.org", "export.arxiv.org"].contains(url.host?.lowercased() ?? ""),
                  ["https", "http"].contains(url.scheme?.lowercased() ?? "") else { return nil }
            value = url.path
            guard let prefix = ["/abs/", "/pdf/", "/html/"].first(where: { value.hasPrefix($0) }) else { return nil }
            value = String(value.dropFirst(prefix.count))
        }
        if value.hasSuffix(".pdf") { value = String(value.dropLast(4)) }
        let pattern = #"^(?:[0-9]{4}\.[0-9]{4,5}|[A-Za-z][A-Za-z.\-]*/[0-9]{7})(?:v[1-9][0-9]*)?$"#
        return value.range(of: pattern, options: .regularExpression) == nil ? nil : value
    }
}

actor ArxivService {
    static let shared = ArxivService()
    private var nextRequest = Date.distantPast
    func paper(id: String) async throws -> ResearchPaper {
        let slot = max(Date(), nextRequest)
        nextRequest = slot.addingTimeInterval(3)
        let delay = slot.timeIntervalSinceNow
        if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
        var url = URLComponents(string: "https://export.arxiv.org/api/query")!
        url.queryItems = [URLQueryItem(name: "id_list", value: id)]
        let data = try await BoundedDownload.data(from: url.url!, limit: 2_000_000)
        return try ArxivFeed.parse(data, requestedID: id)
    }
}

final class ArxivFeed: NSObject, XMLParserDelegate {
    private var path: [String] = []
    private var values: [String: String] = [:]
    private var authors: [String] = []
    private var author = ""
    private var category = ""
    private var inEntry = false
    private var finished = false
    static func parse(_ data: Data, requestedID: String) throws -> ResearchPaper {
        let delegate = ArxivFeed()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        guard parser.parse(), let entryID = delegate.values["id"], ArxivID.parse(entryID) != nil,
              let title = delegate.values["title"], !title.isEmpty, !delegate.authors.isEmpty else {
            throw ResearchError.message("arXiv did not return a paper for this ID. Check the link and try again.")
        }
        func clean(_ value: String) -> String { value.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        return ResearchPaper(id: requestedID, title: clean(title), authors: delegate.authors.map(clean),
                             abstract: clean(delegate.values["summary"] ?? ""),
                             year: String((delegate.values["published"] ?? "").prefix(4)), category: delegate.category)
    }
    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        path.append(name)
        if name == "entry", !finished { inEntry = true }
        guard inEntry else { return }
        if name == "author" { author = "" }
        if name == "primary_category" { category = attributes["term"] ?? "" }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard inEntry, let element = path.last else { return }
        if element == "name", path.contains("author") { author += string }
        if path.count >= 2, path[path.count - 2] == "entry", ["id", "title", "summary", "published"].contains(element) {
            values[element, default: ""] += string
        }
    }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if inEntry && name == "author" { authors.append(author) }
        if inEntry && name == "entry" { inEntry = false; finished = true }
        if !path.isEmpty { path.removeLast() }
    }
}

@MainActor final class PaperLibrary: ObservableObject {
    @Published private(set) var collections: [UUID: [ResearchPaper]] = [:]
    @Published private(set) var busy = false
    @Published var error = ""
    private let file: URL
    private var canSave = true
    init(file: URL = WorkspaceStorage.fileURL.deletingLastPathComponent().appendingPathComponent("papers.json")) {
        self.file = file
        if FileManager.default.fileExists(atPath: file.path) {
            do { collections = try JSONDecoder().decode([UUID: [ResearchPaper]].self, from: Data(contentsOf: file)) }
            catch { self.error = "Could not read the paper library: \(error.localizedDescription)"; canSave = false }
        }
    }
    func add(_ input: String, project: UUID) async -> String? {
        guard !busy else { return nil }
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let id = ArxivID.parse(trimmed) else {
            guard let url = URL(string: trimmed), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else { error = "Enter a paper URL or arXiv ID."; return nil }
            let id = url.absoluteString
            if collections[project, default: []].contains(where: { $0.id == id }) { error = ""; return id }
            let paper = ResearchPaper(id: id, title: url.host ?? id, authors: [], abstract: "", year: "", category: "", sourceURL: id)
            var updated = collections
            updated[project, default: []].insert(paper, at: 0)
            return save(updated) ? id : nil
        }
        if collections[project, default: []].contains(where: { $0.id == id }) { error = ""; return id }
        busy = true; error = ""
        defer { busy = false }
        do {
            let paper = try await ArxivService.shared.paper(id: id)
            var updated = collections
            updated[project, default: []].insert(paper, at: 0)
            return save(updated) ? id : nil
        } catch { self.error = error.localizedDescription; return nil }
    }
    func updateTags(_ text: String, paper: String, project: UUID) {
        var updated = collections
        guard let index = updated[project]?.firstIndex(where: { $0.id == paper }) else { return }
        updated[project]![index].tags = Self.tags(text)
        _ = save(updated)
    }
    static func tags(_ text: String) -> [String] {
        Array(Set(text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty })).sorted()
    }
    @discardableResult func remove(_ paper: String, project: UUID) -> Bool {
        var updated = collections
        updated[project]?.removeAll { $0.id == paper }
        return save(updated)
    }
    @discardableResult func save(_ updated: [UUID: [ResearchPaper]]) -> Bool {
        guard canSave else { return false }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(updated).write(to: file, options: .atomic)
            collections = updated; error = ""; return true
        } catch { self.error = "Could not save papers: \(error.localizedDescription)"; return false }
    }
}

struct PapersPane: View {
    let project: Project
    @ObservedObject var library: PaperLibrary
    @State private var input = ""
    @State private var selected: String?
    @State private var filter = ""
    @State private var tagFilter = "All tags"
    private var papers: [ResearchPaper] { library.collections[project.id] ?? [] }
    private var visible: [ResearchPaper] {
        papers.filter { (tagFilter == "All tags" || $0.tags.contains(tagFilter)) &&
            (filter.isEmpty || ($0.title + " " + $0.authors.joined(separator: " ") + " " + $0.id).localizedCaseInsensitiveContains(filter)) }
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("Paper URL or arXiv ID", text: $input).textFieldStyle(DeskFieldStyle())
                    .onSubmit { add() }
                Button("Add paper") { add() }.disabled(library.busy || input.isEmpty)
                if library.busy { ProgressView().controlSize(.small) }
            }.padding(.horizontal, 16).padding(.vertical, 12).background(DeskStyle.surface)
            if !library.error.isEmpty { DeskErrorBanner(message: library.error, title: "Paper library needs attention").padding(8) }
            HSplitView {
                VStack(spacing: 10) {
                    TextField("Search papers", text: $filter).textFieldStyle(DeskFieldStyle())
                    HStack {
                        DeskChoiceMenu(title: tagFilter, symbol: "line.3.horizontal.decrease",
                                       choices: ["All tags"] + Array(Set(papers.flatMap(\.tags))).sorted(),
                                       selection: tagFilter) { tagFilter = $0 }.fixedSize()
                        Spacer()
                        Text("\(visible.count)").font(DeskTypography.codeSmall).foregroundStyle(DeskStyle.muted)
                    }
                    List {
                        ForEach(visible) { paper in
                            Button { selected = paper.id } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(paper.title).font(DeskTypography.controlLabel).lineLimit(3)
                                    if !paper.tags.isEmpty {
                                        Text(paper.tags.joined(separator: " · "))
                                            .font(DeskTypography.small).foregroundStyle(DeskStyle.muted).lineLimit(2)
                                    }
                                }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                                    .background(selected == paper.id ? DeskStyle.highlight.opacity(0.16) : Color.white.opacity(0.025), in: RoundedRectangle(cornerRadius: DeskRadius.control))
                                    .overlay { RoundedRectangle(cornerRadius: DeskRadius.control).strokeBorder(selected == paper.id ? DeskStyle.highlight.opacity(0.35) : DeskStyle.edge.opacity(0.5), lineWidth: 0.5) }
                                    .contentShape(RoundedRectangle(cornerRadius: DeskRadius.control))
                            }.buttonStyle(.plain)
                                .listRowInsets(EdgeInsets(top: 3, leading: 0, bottom: 3, trailing: 0))
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    Button(role: .destructive) { removePaper(paper.id) } label: {
                                        Label("Remove paper", systemImage: "minus")
                                    }.tint(.red).labelStyle(.iconOnly)
                                }
                                .accessibilityAction(named: Text("Remove paper")) { removePaper(paper.id) }
                        }
                    }
                    .listStyle(.plain).scrollContentBackground(.hidden)
                    .onDeleteCommand { if let selected { removePaper(selected) } }
                    .overlay {
                        if visible.isEmpty {
                            Text(papers.isEmpty ? "Add a paper to this workspace." : "No matching papers.")
                                .font(.caption).foregroundStyle(DeskStyle.muted).padding(12)
                        }
                    }
                }.padding(16).frame(minWidth: 220, idealWidth: 260, maxWidth: 300)
                if let paper = papers.first(where: { $0.id == selected }) {
                    PaperDetail(paper: paper, project: project, library: library).id(paper.id)
                } else {
                    Text("Select a paper").foregroundStyle(DeskStyle.muted).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }.background(DeskStyle.background)
    }
    private func removePaper(_ id: String) {
        if library.remove(id, project: project.id), selected == id { selected = nil }
    }
    private func add() {
        let value = input
        Task { if let id = await library.add(value, project: project.id) { selected = id; input = ""; filter = ""; tagFilter = "All tags" } }
    }
}

private struct PaperDetail: View {
    let paper: ResearchPaper
    let project: Project
    @ObservedObject var library: PaperLibrary
    @State private var tags = ""
    @State private var copied = false
    @State private var showTags = false
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button { NSWorkspace.shared.open(paper.url) } label: {
                    Image(systemName: "arrow.up.right.square")
                }.help(paper.sourceURL == nil ? "Open on arXiv" : "Open paper link")
                    .accessibilityLabel(paper.sourceURL == nil ? "Open on arXiv" : "Open paper link")
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(paper.bibtex, forType: .string)
                    copied = true
                } label: { Image(systemName: copied ? "checkmark" : "doc.on.doc") }
                    .help(copied ? "BibTeX copied" : "Copy BibTeX").accessibilityLabel("Copy BibTeX")
                Button {
                    tags = paper.tags.joined(separator: ", ")
                    showTags.toggle()
                } label: { Image(systemName: showTags ? "tag.fill" : "tag") }
                    .help("Edit tags").accessibilityLabel("Edit tags")
                    .popover(isPresented: $showTags, arrowEdge: .bottom) { tagEditor }
            }.buttonStyle(DeskButtonStyle(compact: true))
                .padding(.horizontal, 16).padding(.vertical, 10).background(DeskStyle.surface)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(paper.title).font(DeskTypography.detailTitle)
                    Text(paper.authors.joined(separator: ", ")).font(DeskTypography.control).foregroundStyle(DeskStyle.muted)
                    Text(paper.abstract).font(DeskTypography.body).lineSpacing(5)
                    Divider()
                    Text(paper.bibtex).font(DeskTypography.codeSmall)
                }.textSelection(.enabled).padding(24).frame(maxWidth: 850, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }.frame(minWidth: 340, maxWidth: .infinity, maxHeight: .infinity)
            .task(id: copied) {
                guard copied else { return }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                copied = false
            }
    }
    private var tagEditor: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Tags").font(DeskTypography.sectionTitle)
            TextField("Tags, separated by commas", text: $tags).textFieldStyle(DeskFieldStyle())
                .onSubmit { saveTags(); if library.error.isEmpty { showTags = false } }
            HStack {
                DeskChoiceMenu(title: "Add tag", choices: ["baseline", "related work", "method", "dataset", "to read"]) { tag in
                    tags = PaperLibrary.tags(tags + "," + tag).joined(separator: ", ")
                }.fixedSize()
                Spacer()
                Button("Save") { saveTags(); if library.error.isEmpty { showTags = false } }
                    .buttonStyle(DeskButtonStyle(compact: true))
            }
        }.padding(16).frame(width: 300).background(DeskStyle.surface)
    }
    private func saveTags() { library.updateTags(tags, paper: paper.id, project: project.id) }
}
