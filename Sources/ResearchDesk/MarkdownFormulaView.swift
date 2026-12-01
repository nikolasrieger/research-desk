import SwiftUI
import WebKit

/// Render locally with bundled KaTeX; formulas never leave the device.
struct MarkdownFormulaView: View {
    let source: String
    var display = true
    @State private var height: CGFloat = 60
    var body: some View {
        FormulaWebView(source: source, display: display, height: $height)
            .frame(maxWidth: .infinity).frame(height: height)
            .accessibilityLabel("Formula: " + source)
    }
}

private struct FormulaWebView: NSViewRepresentable {
    let source: String
    let display: Bool
    @Binding var height: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator(height: $height) }
    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.userContentController.add(context.coordinator, name: "formulaSize")
        let view = WKWebView(frame: .zero, configuration: config)
        view.setValue(false, forKey: "drawsBackground")
        view.navigationDelegate = context.coordinator
        context.coordinator.source = source
        context.coordinator.display = display
        if let directory = Bundle.module.resourceURL?.appendingPathComponent("Math", isDirectory: true) {
            view.loadFileURL(directory.appendingPathComponent("formula.html"), allowingReadAccessTo: directory)
        }
        return view
    }
    func updateNSView(_ view: WKWebView, context: Context) {
        let coordinator = context.coordinator
        coordinator.height = $height
        if coordinator.source != source {
            coordinator.source = source
            if coordinator.loaded { coordinator.render(in: view) }
        }
    }
    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        view.configuration.userContentController.removeScriptMessageHandler(forName: "formulaSize")
        view.navigationDelegate = nil
        view.stopLoading()
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var height: Binding<CGFloat>
        var source = ""
        var display = true
        var loaded = false
        init(height: Binding<CGFloat>) { self.height = height }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            loaded = true
            render(in: webView)
        }
        func render(in view: WKWebView) {
            guard let data = try? JSONSerialization.data(withJSONObject: [source]),
                  let array = String(data: data, encoding: .utf8) else { return }
            view.evaluateJavaScript("window.renderFormula(" + array + "[0], " + (display ? "true" : "false") + ")", completionHandler: nil)
        }
        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let value = message.body as? NSNumber else { return }
            let next = min(1000, max(32, CGFloat(truncating: value)))
            if abs(height.wrappedValue - next) > 1 { height.wrappedValue = next }
        }
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            decisionHandler(action.request.url?.isFileURL == true ? .allow : .cancel)
        }
    }
}
