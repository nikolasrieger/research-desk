import SwiftUI
import WebKit

struct MarkdownFormulaView: View {
    let source: String
    var display = true
    @State private var width: CGFloat = 600
    @State private var snapshot: FormulaSnapshot?
    private var key: FormulaRenderKey { .init(source: source, display: display, width: Int(width.rounded())) }

    var body: some View {
        Group {
            if let snapshot {
                Image(nsImage: snapshot.image).resizable().interpolation(.high)
                    .frame(height: snapshot.height)
            } else {
                Text(source).font(DeskTypography.code).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity)
        .background(GeometryReader { geometry in
            Color.clear.onAppear { width = geometry.size.width }
                .onChange(of: geometry.size.width) { _, value in width = value }
        })
        .task(id: key) {
            let result = await FormulaSnapshotRenderer.shared.render(key)
            if !Task.isCancelled { snapshot = result }
        }
        .onDisappear { snapshot = nil }
        .accessibilityLabel("Formula: " + source)
    }
}

struct FormulaRenderKey: Hashable, Sendable {
    let source: String
    let display: Bool
    let width: Int
    var cacheKey: NSString { "\(width):\(display):\(source)" as NSString }
}

final class FormulaSnapshot: NSObject, @unchecked Sendable {
    let image: NSImage
    let height: CGFloat
    init(image: NSImage, height: CGFloat) { self.image = image; self.height = height }
}

@MainActor final class FormulaSnapshotRenderer: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    static let shared = FormulaSnapshotRenderer()
    private struct Request {
        let id: UUID
        let key: FormulaRenderKey
        let continuation: CheckedContinuation<FormulaSnapshot?, Never>
    }
    private let cache = NSCache<NSString, FormulaSnapshot>()
    private var queue: [Request] = []
    private var current: Request?
    private var webView: WKWebView?
    private var loaded = false
    private var snapshotting = false
    private var currentCancelled = false
    private var timeout: Task<Void, Never>?
    var pendingCount: Int { queue.count + (current == nil ? 0 : 1) }

    override init() {
        super.init()
        cache.totalCostLimit = 24_000_000
        cache.countLimit = 64
    }

    func render(_ key: FormulaRenderKey) async -> FormulaSnapshot? {
        guard key.width > 0, key.width <= 1600, key.source.utf8.count <= 128_000 else { return nil }
        if let result = cache.object(forKey: key.cacheKey) { return result }
        let id = UUID()
        return await withTaskCancellationHandler {
            guard !Task.isCancelled else { return nil }
            return await withCheckedContinuation { continuation in
                if queue.count >= 32 { queue.removeFirst().continuation.resume(returning: nil) }
                queue.append(Request(id: id, key: key, continuation: continuation))
                startNext()
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel(id) }
        }
    }

    func clearCache() { cache.removeAllObjects() }

    private func startNext() {
        guard current == nil, !queue.isEmpty else { return }
        current = queue.removeFirst()
        snapshotting = false
        currentCancelled = false
        if webView == nil {
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            config.userContentController.add(self, name: "formulaSize")
            let view = WKWebView(frame: .zero, configuration: config)
            view.setValue(false, forKey: "drawsBackground")
            view.navigationDelegate = self
            webView = view
            if let directory = Bundle.module.resourceURL?.appendingPathComponent("Math", isDirectory: true) {
                view.loadFileURL(directory.appendingPathComponent("formula.html"), allowingReadAccessTo: directory)
            }
        }
        let id = current!.id
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            self?.complete(id, result: nil)
        }
        if loaded { drawCurrent() }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded = true
        drawCurrent()
    }

    private func drawCurrent() {
        guard let request = current, let webView else { return }
        webView.frame = NSRect(x: 0, y: 0, width: request.key.width, height: 1000)
        guard let data = try? JSONSerialization.data(withJSONObject: [request.key.source, request.key.display, request.id.uuidString]),
              let args = String(data: data, encoding: .utf8) else { complete(request.id, result: nil); return }
        webView.evaluateJavaScript("window.renderFormula(..." + args + ")") { [weak self] _, error in
            if error != nil { self?.complete(request.id, result: nil) }
        }
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let token = body["token"] as? String,
              let request = current, token == request.id.uuidString,
              let value = body["height"] as? NSNumber, let webView, !snapshotting else { return }
        let height = min(1000, max(32, CGFloat(truncating: value)))
        snapshotting = true
        let config = WKSnapshotConfiguration()
        config.rect = CGRect(x: 0, y: 0, width: CGFloat(request.key.width), height: height)
        webView.takeSnapshot(with: config) { [weak self] image, _ in
            guard let self, self.current?.id == request.id else { return }
            let result = image.map { FormulaSnapshot(image: $0, height: height) }
            if let result {
                let cost = min(24_000_000, request.key.width * Int(height) * 16 + request.key.source.utf8.count * 2)
                self.cache.setObject(result, forKey: request.key.cacheKey, cost: cost)
            }
            self.complete(request.id, result: result)
        }
    }

    private func complete(_ id: UUID, result: FormulaSnapshot?) {
        guard current?.id == id else { return }
        timeout?.cancel(); timeout = nil
        let request = current
        current = nil
        request?.continuation.resume(returning: currentCancelled ? nil : result)
        startNext()
    }
    private func cancel(_ id: UUID) {
        if current?.id == id { currentCancelled = true }
        else if let index = queue.firstIndex(where: { $0.id == id }) {
            queue.remove(at: index).continuation.resume(returning: nil)
        }
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        loaded = false
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "formulaSize")
        webView.navigationDelegate = nil
        self.webView = nil
        if let id = current?.id { complete(id, result: nil) }
    }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        decisionHandler(action.request.url?.isFileURL == true ? .allow : .cancel)
    }
}
