import SwiftUI
import AppKit

private struct MarkdownBlock: Identifiable {
    enum Kind { case heading(Int), paragraph, bullet, quote, code, math, rule, table([[String]], [CGFloat]), image(String) }
    let id: Int
    let kind: Kind
    let text: String
}

private final class MarkdownRenderCache: @unchecked Sendable {
    final class Blocks: NSObject {
        let value: [MarkdownBlock]
        init(_ value: [MarkdownBlock]) { self.value = value }
    }
    final class Inline: NSObject {
        let value: AttributedString
        init(_ value: AttributedString) { self.value = value }
    }
    static let shared = MarkdownRenderCache()
    let blocks = NSCache<NSString, Blocks>()
    let inline = NSCache<NSString, Inline>()
    init() {
        blocks.totalCostLimit = 8_000_000; blocks.countLimit = 128
        inline.totalCostLimit = 8_000_000; inline.countLimit = 2048
    }
    func clear() { blocks.removeAllObjects(); inline.removeAllObjects() }
}

struct MarkdownPreview: View, Equatable {
    static func clearRenderCache() { MarkdownRenderCache.shared.clear() }
    let source: String
    var rendersTables = false
    var linksFilePaths = false
    var scrollsVertically = true
    var scrollStorageKey: String? = nil

    private var blocks: [MarkdownBlock] {
        let key = ((rendersTables ? "tables:" : "plain:") + source) as NSString
        if let cached = MarkdownRenderCache.shared.blocks.object(forKey: key) { return cached.value }
        let lines = source.components(separatedBy: .newlines)
        var result: [MarkdownBlock] = []
        var paragraph: [String] = []
        var code: [String] = []
        var inCode = false
        func append(_ kind: MarkdownBlock.Kind, _ text: String) {
            result.append(MarkdownBlock(id: result.count, kind: kind, text: text))
        }
        func flushParagraph() {
            if !paragraph.isEmpty {
                append(.paragraph, paragraph.joined(separator: " "))
                paragraph.removeAll()
            }
        }
        var position = 0
        while position < lines.count {
            let raw = lines[position]
            if !inCode, let formula = MarkdownMathParser.parse(lines, at: position) {
                flushParagraph()
                append(.math, formula.source)
                position += formula.consumed
                continue
            }
            if rendersTables, !inCode, let table = MarkdownTableParser.parse(lines, at: position) {
                flushParagraph()
                append(.table(table.rows, MarkdownTableLayout.columnWidths(table.rows)), "")
                position += table.consumed
                continue
            }
            if rendersTables, !inCode, MarkdownTableParser.isTerminalBorder(raw) {
                flushParagraph()
                var terminal: [String] = []
                while position < lines.count, MarkdownTableParser.isTerminalRow(lines[position]) {
                    terminal.append(lines[position]); position += 1
                }
                append(.code, terminal.joined(separator: "\n"))
                continue
            }
            position += 1
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                flushParagraph()
                if inCode { append(.code, code.joined(separator: "\n")); code.removeAll() }
                inCode.toggle()
                continue
            }
            if inCode { code.append(raw); continue }
            if line.isEmpty { flushParagraph(); continue }
            if let image = NoteImageLink.parse(line) {
                flushParagraph(); append(.image(image.url.absoluteString), image.alt); continue
            }
            let hashes = line.prefix(while: { $0 == "#" }).count
            if (1...6).contains(hashes), line.dropFirst(hashes).hasPrefix(" ") {
                flushParagraph()
                append(.heading(hashes), String(line.dropFirst(hashes + 1)))
            } else if line == "---" || line == "***" {
                flushParagraph()
                append(.rule, "")
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("+ ") {
                flushParagraph()
                append(.bullet, String(line.dropFirst(2)))
            } else if line.hasPrefix("> ") {
                flushParagraph()
                append(.quote, String(line.dropFirst(2)))
            } else if let dot = line.firstIndex(of: "."),
                      line.startIndex != dot,
                      line[..<dot].allSatisfy(\.isNumber),
                      line[line.index(after: dot)...].hasPrefix(" ") {
                flushParagraph()
                append(.bullet, String(line[line.index(dot, offsetBy: 2)...]))
            } else {
                paragraph.append(line)
            }
        }
        flushParagraph()
        if !code.isEmpty { append(.code, code.joined(separator: "\n")) }
        MarkdownRenderCache.shared.blocks.setObject(.init(result), forKey: key, cost: source.utf8.count * 3)
        return result
    }

    var body: some View {
        if scrollsVertically {
            if let scrollStorageKey {
                SavedMarkdownScroll(storageKey: scrollStorageKey) { content }
            } else {
                ScrollView(.vertical) { content }
            }
        } else {
            content
        }
    }

    private var content: some View {
            LazyVStack(alignment: .leading, spacing: 16) {
                ForEach(blocks) { block in
                    switch block.kind {
                    case .heading(let level):
                        inline(block.text)
                            .font(DeskTypography.markdownHeading(level))
                            .padding(.top, level == 1 ? 10 : 4)
                    case .paragraph:
                        prose(block.text)
                    case .bullet:
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text("•").font(DeskTypography.markdownBody).foregroundStyle(DeskStyle.accent)
                            prose(block.text)
                        }
                    case .quote:
                        HStack(alignment: .top, spacing: 12) {
                            RoundedRectangle(cornerRadius: 2).fill(DeskStyle.accent.opacity(0.45)).frame(width: 3)
                            prose(block.text).foregroundStyle(DeskStyle.muted)
                        }.padding(.vertical, 3)
                    case .math:
                        MarkdownFormulaView(source: block.text)
                    case .code:
                        MarkdownCodeBlock(text: block.text, scrollsHorizontally: rendersTables)
                    case .table(let rows, let widths):
                        MarkdownOverflowScroll {
                            Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                                ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, row in
                                    GridRow {
                                        ForEach(Array(row.enumerated()), id: \.offset) { column, cell in
                                            inline(MarkdownTableLayout.cellText(cell))
                                                .font(.system(size: 12, weight: rowIndex == 0 ? .semibold : .regular, design: .monospaced))
                                                .lineLimit(nil)
                                                .frame(width: widths[column], alignment: .topLeading)
                                                .fixedSize(horizontal: false, vertical: true)
                                                .padding(10)
                                                .frame(maxHeight: .infinity, alignment: .topLeading)
                                                .background(rowIndex == 0 ? DeskStyle.raised : DeskStyle.surface)
                                                .overlay(Rectangle().stroke(DeskStyle.edge, lineWidth: 0.5))
                                        }
                                    }
                                }
                            }
                        }
                    case .image(let url):
                        NoteImagePreview(url: URL(string: url), alt: block.text)
                    case .rule:
                        Rectangle().fill(DeskStyle.edge).frame(height: 1).padding(.vertical, 4)
                    }
                }
            }
            .scrollTargetLayout()
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(32)
            .textSelection(.enabled)
    }

    @ViewBuilder private func prose(_ source: String) -> some View {
        if MarkdownMathParser.containsInlineMath(source) {
            MarkdownFormulaView(source: source, display: false)
        } else {
            inline(source).font(DeskTypography.markdownBody).lineSpacing(5)
        }
    }

    private func inline(_ source: String) -> Text {
        let key = ((linksFilePaths ? "links:" : "plain:") + source) as NSString
        if let value = MarkdownRenderCache.shared.inline.object(forKey: key) {
            return Text(value.value)
        }
        if let value = try? AttributedString(markdown: linksFilePaths ? AgentFileLink.linkCodePaths(source) : source, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
            MarkdownRenderCache.shared.inline.setObject(.init(value), forKey: key, cost: source.utf8.count * 4)
            return Text(value)
        }
        return Text(source)
    }
}

/// Parse only complete display-math blocks, leaving unclosed delimiters as text.
enum MarkdownMathParser {
    static func containsInlineMath(_ text: String) -> Bool {
        // Require a complete, non-whitespace expression; ignore escaped dollars and code spans.
        var inCode = false, escaped = false
        let characters = Array(text)
        var start: Int? = nil
        for index in characters.indices {
            let char = characters[index]
            if escaped { escaped = false; continue }
            if char == "\\" { escaped = true; continue }
            if char == "`" { inCode.toggle(); start = nil; continue }
            guard !inCode, char == "$" else { continue }
            if let first = start, index > first + 1,
               !characters[first + 1].isWhitespace, !characters[index - 1].isWhitespace { return true }
            start = index
        }
        return false
    }
    static func parse(_ lines: [String], at index: Int) -> (source: String, consumed: Int)? {
        guard lines.indices.contains(index) else { return nil }
        let first = lines[index].trimmingCharacters(in: .whitespaces)
        guard first.hasPrefix("$$") else { return nil }
        let after = String(first.dropFirst(2))
        if let end = after.range(of: "$$") {
            guard after[end.upperBound...].trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            return (String(after[..<end.lowerBound]), 1)
        }
        var parts = after.isEmpty ? [] : [after]
        var cursor = index + 1
        while cursor < lines.count {
            let line = lines[cursor]
            if let end = line.range(of: "$$") {
                guard line[end.upperBound...].trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
                parts.append(String(line[..<end.lowerBound]))
                return (parts.joined(separator: "\n"), cursor - index + 1)
            }
            parts.append(line)
            cursor += 1
        }
        return nil
    }
}

/// Pipe tables keep cell boundaries; terminal box-drawing tables retain monospace alignment.
enum MarkdownTableParser {
    static func cells(_ line: String) -> [String] {
        var source = line.trimmingCharacters(in: .whitespaces)
        if source.hasPrefix("|") { source.removeFirst() }
        if source.hasSuffix("|"), !source.hasSuffix("\\|") { source.removeLast() }
        var result: [String] = [], cell = ""
        var escaped = false, inCode = false
        for character in source {
            if escaped { cell.append(character); escaped = false; continue }
            if character == "\\" { escaped = true; continue }
            if character == "`" { inCode.toggle(); cell.append(character); continue }
            if character == "|", !inCode { result.append(cell.trimmingCharacters(in: .whitespaces)); cell = "" }
            else { cell.append(character) }
        }
        if escaped { cell.append("\\") }
        result.append(cell.trimmingCharacters(in: .whitespaces))
        return result
    }
    static func parse(_ lines: [String], at index: Int) -> (rows: [[String]], consumed: Int)? {
        guard index + 1 < lines.count, lines[index].contains("|") else { return nil }
        let header = cells(lines[index]), separators = cells(lines[index + 1])
        guard header.count >= 2, separators.count == header.count,
              separators.allSatisfy({ $0.range(of: #"^:?-{3,}:?$"#, options: .regularExpression) != nil }) else { return nil }
        var rows = [header], cursor = index + 2
        while cursor < lines.count, lines[cursor].contains("|"), !lines[cursor].trimmingCharacters(in: .whitespaces).isEmpty {
            let row = cells(lines[cursor])
            guard row.count == header.count else { break }
            rows.append(row); cursor += 1
        }
        return (rows, cursor - index)
    }
    static func isTerminalBorder(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return ["┌", "╔", "╭", "┏", "┍"].contains(where: { trimmed.hasPrefix($0) }) ||
            (trimmed.hasPrefix("+") && trimmed.contains("---") && trimmed.hasSuffix("+"))
    }
    static func isTerminalRow(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return !trimmed.isEmpty && ["│", "┃", "║", "┌", "┐", "└", "┘", "├", "┤", "┼", "╭", "╰", "╔", "╚", "╠", "┏", "┗", "┣", "┍", "+", "|"].contains(where: { trimmed.hasPrefix($0) })
    }
}

/// A finite width proposal makes Text wrap even inside the horizontal table scroller.
enum MarkdownTableLayout {
    static func cellText(_ source: String) -> String {
        source.replacingOccurrences(of: #"(?i)<br\s*/?>"#, with: "\n", options: .regularExpression)
    }
    static func columnWidths(_ rows: [[String]]) -> [CGFloat] {
        RenderWorkCache.shared.tableWidths(rows) {
        let count = rows.map(\.count).max() ?? 0
        return (0..<count).map { column in
            let widest = rows.filter { $0.indices.contains(column) }.flatMap {
                cellText($0[column]).components(separatedBy: .newlines)
            }.map { ($0 as NSString).size(withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)]).width }.max() ?? 0
            return min(260, max(90, ceil(widest)))
        }
        }
    }
}

/// Measure the unconstrained content so short blocks fit naturally and tall blocks
/// get their own vertical scrollbar instead of a compressed, clipped viewport.
private struct MarkdownOverflowScroll<Content: View>: View {
    @ViewBuilder let content: Content
    @State private var contentHeight: CGFloat = 200

    var body: some View {
        ScrollView([.horizontal, .vertical], showsIndicators: true) {
            content
                .fixedSize(horizontal: true, vertical: true)
                .background {
                    GeometryReader { geometry in
                        Color.clear.preference(key: MarkdownContentHeight.self, value: geometry.size.height)
                    }
                }
                // Leave room for the horizontal scrollbar below the last row.
                .padding(.bottom, 16)
                .padding(.trailing, 16)
        }
        .scrollIndicators(.visible)
        .frame(height: min(400, contentHeight + 16))
        .frame(maxWidth: .infinity, alignment: .leading)
        .onPreferenceChange(MarkdownContentHeight.self) { contentHeight = $0 }
    }
}

private struct MarkdownContentHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct MarkdownCodeBlock: View {
    let text: String
    let scrollsHorizontally: Bool
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(text, forType: .string)
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(DeskTypography.small).frame(width: 24, height: 24)
                }.buttonStyle(.plain).foregroundStyle(DeskStyle.muted)
                    .help(copied ? "Copied" : "Copy code")
                    .accessibilityLabel(copied ? "Copied code" : "Copy code")
            }.padding(.horizontal, 6).padding(.top, 4)
            if scrollsHorizontally {
                MarkdownOverflowScroll {
                    Text(text).font(DeskTypography.code)
                        .fixedSize(horizontal: true, vertical: true)
                        .padding(.horizontal, 15).padding(.bottom, 15)
                }
            } else {
                Text(text).font(DeskTypography.code)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 15).padding(.bottom, 15)
            }
        }
        .background(scrollsHorizontally ? DeskStyle.surface : DeskStyle.background, in: RoundedRectangle(cornerRadius: DeskRadius.control))
        .overlay(RoundedRectangle(cornerRadius: DeskRadius.control).strokeBorder(DeskStyle.edge, lineWidth: 0.5))
        .task(id: copied) {
            guard copied else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            copied = false
        }
    }
}

private struct SavedMarkdownScroll<Content: View>: View {
    let storageKey: String
    let content: Content
    @State private var position: Int?
    private let defaults = UserDefaults(suiteName: WorkspaceStorage.domain) ?? .standard
    init(storageKey: String, @ViewBuilder content: () -> Content) {
        self.storageKey = storageKey
        self.content = content()
        let defaults = UserDefaults(suiteName: WorkspaceStorage.domain) ?? .standard
        self._position = State(initialValue: defaults.object(forKey: storageKey) as? Int)
    }
    var body: some View {
        ScrollView(.vertical) { content }
            .scrollPosition(id: $position, anchor: .top)
            .onChange(of: position) { _, value in
                if let value { defaults.set(value, forKey: storageKey) }
            }
    }
}
