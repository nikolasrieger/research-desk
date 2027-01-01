import Foundation
import PDFKit

/// Created by a worker and subsequently used only by the preview UI.
final class LoadedFilePreview: @unchecked Sendable {
    var content: PreviewContent?
    var html: ArtifactHTMLFile?
    var pdf: PDFDocument?
    var media: MediaPreviewFile?
    var cost = 0
}

/// Cache only files actually selected, with bounded memory and local-file change detection.
final class FilePreviewCache: @unchecked Sendable {
    private struct Entry {
        let value: LoadedFilePreview
        let version: String
        let checked: Date
    }
    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private var recency: [String] = []
    let capacity: Int
    let byteLimit: Int
    let lifetime: TimeInterval
    init(capacity: Int = 4, byteLimit: Int = 32_000_000, lifetime: TimeInterval = 30) {
        self.capacity = capacity; self.byteLimit = byteLimit; self.lifetime = lifetime
    }
    func peek(for key: String, now: Date = Date()) -> LoadedFilePreview? {
        lock.lock(); defer { lock.unlock() }
        guard let entry = entries[key], now.timeIntervalSince(entry.checked) < lifetime else { return nil }
        recency.removeAll { $0 == key }; recency.append(key)
        return entry.value
    }
    func value(for key: String, version: String, now: Date = Date()) -> LoadedFilePreview? {
        lock.lock(); defer { lock.unlock() }
        guard let entry = entries[key] else { return nil }
        guard entry.version == version, now.timeIntervalSince(entry.checked) < lifetime else {
            entries.removeValue(forKey: key); recency.removeAll { $0 == key }; return nil
        }
        recency.removeAll { $0 == key }; recency.append(key)
        return entry.value
    }
    func insert(_ value: LoadedFilePreview, for key: String, version: String, now: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        entries.removeValue(forKey: key); recency.removeAll { $0 == key }
        guard value.cost <= byteLimit else { return }
        entries[key] = Entry(value: value, version: version, checked: now); recency.append(key)
        while entries.count > capacity || entries.values.reduce(0, { $0 + $1.value.cost }) > byteLimit {
            guard !recency.isEmpty else { break }
            entries.removeValue(forKey: recency.removeFirst())
        }
    }
}

enum FilePreviewLoader {
    private static let cache = FilePreviewCache()
    static let textLimit = 200_000

    static func cached(project: Project, path: String) -> LoadedFilePreview? {
        cache.peek(for: project.host + "\n" + project.path + "\n" + path)
    }

    static func load(project: Project, path: String, force: Bool = false, cancellation: PreviewCancellation) throws -> LoadedFilePreview {
        try cancellation.check()
        let key = project.host + "\n" + project.path + "\n" + path
        let version: String
        if project.isRemote { version = "remote" }
        else {
            let values = try URL(fileURLWithPath: path).resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            version = "\(values.contentModificationDate?.timeIntervalSince1970 ?? 0):\(values.fileSize ?? 0)"
        }
        if !force, let existing = cache.value(for: key, version: version) { return existing }
        var path = path, project = project
        if project.isRemote, path.hasPrefix("~/") {
            let script = "import os,sys,json; print(json.dumps(os.path.expanduser(sys.argv[1])))"
            let (output, failure, status) = Command.ssh(project.host, "python3 -c " + Command.shellQuote(script) + " " + Command.shellQuote(path), cancellation: cancellation)
            guard status == 0, let data = output.data(using: .utf8), let expanded = try? JSONDecoder().decode(String.self, from: data) else {
                throw ResearchError.message(failure.isEmpty ? "Could not resolve the remote home directory." : failure)
            }
            path = expanded; project.path = URL(fileURLWithPath: path).deletingLastPathComponent().path
        }
        try cancellation.check()
        let result = LoadedFilePreview()
        if FilePreview.isMovie(path) {
            result.media = try MediaPreviewFile.load(project: project, path: path, cancellation: cancellation)
            return result
        }
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        if ["html", "htm"].contains(ext) {
            if project.isRemote { result.html = try ArtifactHTML.snapshot(project: project, path: path, force: force, prefetchLinkedDocuments: false, cancellation: cancellation) }
            else if !FileManager.default.isReadableFile(atPath: path) { throw ResearchError.message("File could not be read: " + path) }
            return result
        }
        let data: Data
        var partialText = false
        if TeXDocumentSource.editableExtensions.contains(ext) {
            // Fetch only the beginning of logs/source files, including files beyond the old 15 MB limit.
            let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("preview-text-" + UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: temporary) }
            let byteLimit = 800_004
            try FileBrowserIO.copyFile(project, path: path, to: temporary, prefix: byteLimit, cancellation: cancellation)
            var prefix = try Data(contentsOf: temporary)
            partialText = prefix.count == byteLimit
            if partialText, String(data: prefix, encoding: .utf8) == nil {
                // A byte-limited transfer may end in the middle of a UTF-8 scalar.
                for removed in 1...3 where prefix.count >= removed {
                    let candidate = Data(prefix.dropLast(removed))
                    if String(data: candidate, encoding: .utf8) != nil { prefix = candidate; break }
                }
            }
            data = prefix
        } else {
            let (bytes, failure) = Command.fileData(project, path: path, cancellation: cancellation)
            guard let bytes else { throw ResearchError.message(failure) }
            data = bytes
        }
        try cancellation.check()
        result.cost = data.count
        if ext == "pdf" {
            guard let document = PDFDocument(data: data) else { throw ResearchError.message("This file is not a readable PDF.") }
            result.pdf = document
        } else {
            result.content = PreviewContent(data: data, extension: ext, textLimit: textLimit, sourceWasTruncated: partialText)
            result.cost += result.content?.text?.utf8.count ?? 0
            if let image = result.content?.image?.representations.first {
                result.cost += image.pixelsWide * image.pixelsHigh * 4
            }
        }
        try cancellation.check()
        if ext != "gif" { cache.insert(result, for: key, version: version) }
        return result
    }
}
