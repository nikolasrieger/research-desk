import SwiftUI
import AppKit
import PDFKit

/// A controlled PDF preview: replace the document without resetting the requested page.
struct TeXPDFDocumentView: NSViewRepresentable {
    let document: PDFDocument
    let page: Int
    let pageChanged: (Int) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(pageChanged: pageChanged) }
    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.backgroundColor = DeskStyle.terminalBackground
        context.coordinator.observe(view)
        return view
    }
    func updateNSView(_ view: PDFView, context: Context) {
        context.coordinator.pageChanged = pageChanged
        context.coordinator.apply(document: document, page: page, to: view)
    }
    static func dismantleNSView(_ view: PDFView, coordinator: Coordinator) { coordinator.stop() }

    @MainActor final class Coordinator {
        var pageChanged: (Int) -> Void
        private var observer: NSObjectProtocol?
        private var restoring = false
        private var requestedPage = 1
        private var generation = 0
        init(pageChanged: @escaping (Int) -> Void) { self.pageChanged = pageChanged }
        func observe(_ view: PDFView) {
            observer = NotificationCenter.default.addObserver(forName: .PDFViewPageChanged, object: view, queue: .main) { [weak self, weak view] _ in
                MainActor.assumeIsolated {
                    guard let self, let view, !self.restoring, let document = view.document, let page = view.currentPage else { return }
                    let index = document.index(for: page)
                    guard index != NSNotFound, index + 1 != self.requestedPage else { return }
                    self.requestedPage = index + 1
                    self.pageChanged(index + 1)
                }
            }
        }
        func apply(document: PDFDocument, page: Int, to view: PDFView) {
            let target = min(max(1, page), max(1, document.pageCount))
            guard view.document !== document || requestedPage != target else { return }
            requestedPage = target
            generation += 1
            let revision = generation
            restoring = true
            if view.document !== document { view.document = document }
            // Wait for PDFKit to lay out the newly assigned document before navigating.
            DispatchQueue.main.async { [weak self, weak view] in
                guard let self, let view, self.generation == revision, view.document === document else { return }
                view.layoutSubtreeIfNeeded()
                if let page = document.page(at: target - 1) { view.go(to: page) }
                self.restoring = false
            }
        }
        func stop() {
            generation += 1
            if let observer { NotificationCenter.default.removeObserver(observer); self.observer = nil }
        }
        isolated deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }
    }
}

/// Save the logical source line at the top, rather than a pixel offset that changes when lines wrap.
@MainActor final class SourceEditorPosition {
    private weak var scroll: NSScrollView?
    private weak var editor: NSTextView?
    private let key: String
    private let defaults: UserDefaults
    private var lineStarts: [Int]
    private var observer: NSObjectProtocol?
    private var restoring = true

    init(scroll: NSScrollView, editor: NSTextView, key: String, defaults: UserDefaults) {
        self.scroll = scroll; self.editor = editor; self.key = key; self.defaults = defaults
        lineStarts = SourceLineNumbers.starts(in: editor.string)
        DispatchQueue.main.async { [weak self] in self?.restore() }
    }
    func textChanged() { if let editor { lineStarts = SourceLineNumbers.starts(in: editor.string) } }

    func save() {
        guard !restoring, let scroll, let editor, editor.window != nil,
              scroll.contentView.bounds.height > 0, let layout = editor.layoutManager,
              let container = editor.textContainer, layout.numberOfGlyphs > 0 else { return }
        let y = max(0, scroll.contentView.bounds.minY - editor.textContainerInset.height)
        let glyph = min(layout.numberOfGlyphs - 1, layout.glyphIndex(for: NSPoint(x: 0, y: y), in: container))
        let character = layout.characterIndexForGlyph(at: glyph)
        var low = 0, high = lineStarts.count
        while low < high {
            let middle = (low + high) / 2
            if lineStarts[middle] <= character { low = middle + 1 } else { high = middle }
        }
        let line = max(0, low - 1)
        let first = min(layout.numberOfGlyphs - 1, layout.glyphIndexForCharacter(at: lineStarts[line]))
        let top = layout.lineFragmentRect(forGlyphAt: first, effectiveRange: nil).minY + editor.textContainerInset.height
        defaults.set(line, forKey: key + ".line")
        defaults.set(Double(scroll.contentView.bounds.minY - top), forKey: key + ".offset")
    }
    private func restore() {
        guard let scroll, let editor, let layout = editor.layoutManager, let container = editor.textContainer else { return }
        scroll.layoutSubtreeIfNeeded()
        if defaults.object(forKey: key + ".line") != nil {
            layout.ensureLayout(for: container)
        }
        if defaults.object(forKey: key + ".line") != nil, layout.numberOfGlyphs > 0 {
            let line = min(max(0, defaults.integer(forKey: key + ".line")), lineStarts.count - 1)
            let first = min(layout.numberOfGlyphs - 1, layout.glyphIndexForCharacter(at: lineStarts[line]))
            let lastCharacter = line + 1 < lineStarts.count ? max(lineStarts[line], lineStarts[line + 1] - 1) : max(0, (editor.string as NSString).length - 1)
            let last = min(layout.numberOfGlyphs - 1, layout.glyphIndexForCharacter(at: lastCharacter))
            let top = layout.lineFragmentRect(forGlyphAt: first, effectiveRange: nil).minY + editor.textContainerInset.height
            let bottom = layout.lineFragmentRect(forGlyphAt: last, effectiveRange: nil).maxY + editor.textContainerInset.height
            let inside = min(max(-editor.textContainerInset.height, defaults.double(forKey: key + ".offset")), max(0, bottom - top - 1))
            let maximum = max(0, editor.bounds.height - scroll.contentView.bounds.height)
            scroll.contentView.scroll(to: NSPoint(x: 0, y: min(maximum, max(0, top + inside))))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        restoring = false
        scroll.contentView.postsBoundsChangedNotifications = true
        observer = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.save() }
        }
    }
    isolated deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }
}
