import AppKit

enum SourceLineNumbers {
    /// UTF-16 offsets match NSTextView, including CRLF and non-ASCII source.
    static func starts(in text: String) -> [Int] {
        let source = text as NSString
        var result = [0]
        var offset = 0
        while offset < source.length {
            var end = 0
            var contentsEnd = 0
            source.getLineStart(nil, end: &end, contentsEnd: &contentsEnd,
                                for: NSRange(location: offset, length: 0))
            if end > contentsEnd { result.append(end) }
            offset = end
        }
        return result
    }
}

/// Uses the editor's actual line fragments so wrapped lines and scrolling stay aligned.
final class SourceLineNumberRuler: NSRulerView {
    private weak var editor: NSTextView?
    private var source = ""
    private(set) var lineStarts = [0]
    private let numberFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)

    override var isFlipped: Bool { true }
    override var wantsDefaultClipping: Bool { true }

    init(scrollView: NSScrollView, editor: NSTextView) {
        self.editor = editor
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        clientView = editor
        ruleThickness = 36
        scrollView.contentView.postsBoundsChangedNotifications = true
        editor.postsFrameChangedNotifications = true
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(refresh), name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        center.addObserver(self, selector: #selector(refresh), name: NSView.frameDidChangeNotification, object: editor)
        center.addObserver(self, selector: #selector(refresh), name: NSText.didChangeNotification, object: editor)
        refresh()
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc func refresh() {
        guard let editor else { return }
        if source != editor.string {
            source = editor.string
            lineStarts = SourceLineNumbers.starts(in: source)
            let digits = (String(lineStarts.count) as NSString).size(withAttributes: [.font: numberFont]).width
            let width = max(36, ceil(digits) + 20)
            if ruleThickness != width { ruleThickness = width }
        }
        needsDisplay = true
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let editor, let layout = editor.layoutManager, let container = editor.textContainer else { return }
        // AppKit may pass an expanded dirty rect; clip to the editor viewport,
        // never to that dirty rect, so scrolled labels cannot paint over siblings.
        guard let viewport = scrollView?.contentView else { return }
        let viewportRect = viewport.convert(viewport.bounds, to: self)
        let clip = bounds.intersection(NSRect(x: bounds.minX, y: viewportRect.minY,
                                              width: bounds.width, height: viewportRect.height))
        guard !clip.isEmpty else { return }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSBezierPath(rect: clip).addClip()
        let visible = rect.intersection(clip)
        layout.ensureLayout(for: container)
        let attributes: [NSAttributedString.Key: Any] = [.font: numberFont, .foregroundColor: NSColor.secondaryLabelColor]
        let length = (editor.string as NSString).length
        for (index, offset) in lineStarts.enumerated() {
            let fragment: NSRect
            if offset < length {
                let glyph = layout.glyphIndexForCharacter(at: offset)
                fragment = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            } else {
                fragment = layout.extraLineFragmentRect
            }
            let origin = editor.convert(NSPoint(x: 0, y: fragment.minY + editor.textContainerOrigin.y), to: self)
            let label = String(index + 1) as NSString
            let size = label.size(withAttributes: attributes)
            let height = max(fragment.height, layout.defaultLineHeight(for: editor.font ?? numberFont))
            let y = origin.y + (height - size.height) / 2
            if y + size.height < visible.minY { continue }
            if y > visible.maxY { break }
            label.draw(at: NSPoint(x: ruleThickness - size.width - 10, y: y), withAttributes: attributes)
        }
    }
}
