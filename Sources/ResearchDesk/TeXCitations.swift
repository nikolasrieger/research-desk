import Foundation

/// Citation offsets use UTF-16 to match NSTextView, including text containing emoji.
enum TeXCitations {
    static func keys(in bibliography: String) -> [String] {
        matches(#"(?im)^\s*@(?!(?:comment|string|preamble)\b)[a-z]+\s*\{\s*([^\s,{}]+)\s*,"#, in: bibliography)
    }

    static func matches(_ pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let source = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: source.length)).map { source.substring(with: $0.range(at: 1)) }
    }

    static func completionRange(in text: String, caret: Int) -> NSRange? {
        let source = text as NSString
        guard caret >= 0, caret <= source.length else { return nil }
        let prefix = source.substring(to: caret)
        guard let regex = try? NSRegularExpression(pattern: #"\\(?:[A-Za-z]*cite[A-Za-z]*|nocite)\*?(?:\[[^\]\n]*\])*\{[^{}\n]*$"#),
              let match = regex.firstMatch(in: prefix, range: NSRange(location: 0, length: caret)) else { return nil }
        let context = (prefix as NSString).substring(with: match.range)
        guard let brace = context.lastIndex(of: "{") else { return nil }
        let fragment = context[context.index(after: brace)...].split(separator: ",", omittingEmptySubsequences: false).last ?? ""
        let trimmed = fragment.drop(while: { $0.isWhitespace })
        return NSRange(location: caret - trimmed.utf16.count, length: trimmed.utf16.count)
    }

    static func load(source: TeXDocumentSource, text: String, io: TeXRemoteIO, bibliographyDrafts: [String: String] = [:]) -> [String] {
        let clean = text.replacingOccurrences(of: #"(?m)(?<!\\)%.*$"#, with: "", options: .regularExpression)
        let references = matches(#"\\(?:bibliography|addbibresource)(?:\[[^\]]*\])?\s*\{([^}]+)\}"#, in: clean)
            .flatMap { $0.components(separatedBy: ",") }
        var keys = matches(#"\\bibitem(?:\[[^\]]*\])?\s*\{([^}]+)\}"#, in: clean)
        for reference in Set(references) {
            var name = reference.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.hasSuffix(".bib") { name += ".bib" }
            let url = URL(fileURLWithPath: source.path).deletingLastPathComponent().appendingPathComponent(name).standardizedFileURL
            guard FileBrowserIO.containsPath(url.path, in: source.root) else { continue }
            let contents: String?
            if let draft = bibliographyDrafts[url.path] { keys += self.keys(in: draft); continue }
            if source.isRemote {
                contents = (try? io.transport.run(host: source.host, script: TeXRemoteIO.readScript,
                    arguments: [source.root, url.path], input: nil)).map { String(decoding: $0, as: UTF8.self) }
            } else {
                guard FileBrowserIO.containsPath(url.resolvingSymlinksInPath().path, in: URL(fileURLWithPath: source.root).resolvingSymlinksInPath().path),
                      ((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? Int.max) <= 15_000_000 else { continue }
                contents = try? String(contentsOf: url, encoding: .utf8)
            }
            if let contents { keys += self.keys(in: contents) }
        }
        return Array(Set(keys)).sorted()
    }
}
