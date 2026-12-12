import Foundation

@MainActor enum DeskMemoryPressure {
    private static var source: DispatchSourceMemoryPressure?
    static func start() {
        guard source == nil else { return }
        let monitor = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        monitor.setEventHandler {
            MainActor.assumeIsolated {
                MarkdownPreview.clearRenderCache()
                RenderWorkCache.shared.clear()
                FormulaSnapshotRenderer.shared.clearCache()
                BrowserWebViewStore.releaseInactiveViews()
                BriefAgentStore.shared.releaseIdleConnections()
            }
        }
        source = monitor
        monitor.resume()
    }
}
