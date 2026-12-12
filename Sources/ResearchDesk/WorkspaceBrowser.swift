import SwiftUI
import WebKit
import AppKit

private struct BrowserTab: Codable, Identifiable {
    var id = UUID()
    var url = "https://www.google.com"
    var title: String? = nil
}

struct WorkspaceBrowser: View {
    let project: Project
    @StateObject private var webViews = BrowserWebViewStore()
    @State private var tabs: [BrowserTab] = []
    @State private var selected: UUID?
    @State private var address = ""
    @State private var revision = 0
    @State private var webError = ""
    private var key: String { "browserTabs." + project.id.uuidString }
    private var selectedKey: String { key + ".selected" }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                ScrollView(.horizontal) {
                    HStack(spacing: 4) {
                        ForEach(tabs) { tab in
                            HStack(spacing: 8) {
                                Button { choose(tab) } label: {
                                    HStack(spacing: 7) {
                                        Image(systemName: "globe").font(.system(size: 11))
                                        Text(tab.title?.isEmpty == false ? tab.title! : (URL(string: tab.url)?.host ?? "New tab"))
                                            .lineLimit(1).truncationMode(.tail)
                                    }
                                    .frame(maxWidth: 145, alignment: .leading)
                                    .contentShape(Rectangle())
                                }.buttonStyle(.plain)
                                Button { close(tab) } label: {
                                    Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                                        .frame(width: 18, height: 18).contentShape(Rectangle())
                                }.buttonStyle(.plain).help("Close tab")
                            }
                            .font(DeskTypography.control)
                            .foregroundStyle(selected == tab.id ? DeskStyle.accent : DeskStyle.muted)
                            .padding(.leading, 11).padding(.trailing, 5).frame(height: 32)
                            .background(selected == tab.id ? DeskStyle.raised : Color.clear, in: RoundedRectangle(cornerRadius: DeskRadius.control))
                        }
                    }
                }.scrollIndicators(.hidden)
                Button { add() } label: { Image(systemName: "plus").frame(width: 28, height: 28) }
                    .buttonStyle(.plain).foregroundStyle(DeskStyle.muted).help("New tab")
            }.padding(.horizontal, 10).padding(.vertical, 7).background(DeskStyle.surface)
            HStack {
                TextField("Address", text: $address).textFieldStyle(DeskFieldStyle()).onSubmit(navigate)
                Button { navigate() } label: { Image(systemName: "arrow.right") }.help("Go")
                Button { revision += 1 } label: { Image(systemName: "arrow.clockwise") }.help("Reload")
                Button {
                    if let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                        NSWorkspace.shared.open(url)
                    }
                } label: { Image(systemName: "arrow.up.forward.square") }
                    .help("Open in default browser").accessibilityLabel("Open in default browser")
            }.padding(8)
            if URL(string: address)?.scheme?.lowercased() == "http" {
                Label("Connection is not encrypted", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12).padding(.bottom, 6)
            }
            if !webError.isEmpty {
                DeskErrorBanner(message: webError, title: "Could not open page", onDismiss: { webError = "" }).padding(8)
            }
            if let tab = tabs.first(where: { $0.id == selected }), let url = URL(string: tab.url) {
                BrowserWebView(store: webViews, tabID: tab.id, url: url, revision: revision, error: $webError) { url, title in
                    guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
                    tabs[index].url = url.absoluteString
                    tabs[index].title = title
                    if selected == tab.id { address = url.absoluteString }
                    save()
                }.id(tab.id)
            }
        }.onAppear(perform: restore)
    }
    private func restore() {
        guard tabs.isEmpty else { return }
        let defaults = UserDefaults(suiteName: WorkspaceStorage.domain) ?? .standard
        tabs = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([BrowserTab].self, from: $0) } ?? []
        if tabs.isEmpty { tabs = [BrowserTab()] }
        let stored = defaults.string(forKey: selectedKey).flatMap(UUID.init(uuidString:))
        choose(tabs.first(where: { $0.id == stored }) ?? tabs[0])
    }
    private func save() {
        let defaults = UserDefaults(suiteName: WorkspaceStorage.domain) ?? .standard
        if let data = try? JSONEncoder().encode(tabs) { defaults.set(data, forKey: key) }
        defaults.set(selected?.uuidString, forKey: selectedKey)
    }
    private func choose(_ tab: BrowserTab) { selected = tab.id; address = tab.url; webError = ""; save() }
    private func add() { let tab = BrowserTab(); tabs.append(tab); choose(tab) }
    private func close(_ tab: BrowserTab) {
        webViews.remove(tab.id)
        tabs.removeAll { $0.id == tab.id }
        if tabs.isEmpty { tabs = [BrowserTab()] }
        if selected == tab.id { choose(tabs[0]) } else { save() }
    }
    private func navigate() {
        let value = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = value.contains("://") ? value : "https://" + value
        guard let url = URL(string: candidate), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil,
              let index = tabs.firstIndex(where: { $0.id == selected }) else { return }
        tabs[index].url = url.absoluteString
        address = url.absoluteString
        revision += 1
        save()
    }
}

@MainActor final class BrowserWebViewStore: ObservableObject {
    private static let stores = NSHashTable<BrowserWebViewStore>.weakObjects()
    private var views: [UUID: WKWebView] = [:]
    private var recency: [UUID] = []
    let capacity: Int
    var retainedIDs: [UUID] { recency }
    init(capacity: Int = 4) { self.capacity = max(1, capacity); Self.stores.add(self) }
    static func releaseInactiveViews() {
        for store in stores.allObjects {
            for id in store.recency.dropLast() { store.remove(id) }
        }
    }
    func view(for id: UUID) -> (WKWebView, Bool) {
        recency.removeAll { $0 == id }
        recency.append(id)
        if let view = views[id] { return (view, false) }
        while views.count >= capacity, let oldest = recency.first, oldest != id { remove(oldest) }
        let view = WKWebView()
        views[id] = view
        return (view, true)
    }
    func remove(_ id: UUID) {
        recency.removeAll { $0 == id }
        if let view = views.removeValue(forKey: id) {
            view.stopLoading()
            view.navigationDelegate = nil
            view.uiDelegate = nil
        }
    }
}

private struct BrowserWebView: NSViewRepresentable {
    let store: BrowserWebViewStore
    let tabID: UUID
    let url: URL
    let revision: Int
    @Binding var error: String
    let onNavigate: (URL, String?) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(error: $error, onNavigate: onNavigate) }
    func makeNSView(context: Context) -> WKWebView {
        let (view, isNew) = store.view(for: tabID)
        context.coordinator.revision = revision
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        if isNew { view.load(URLRequest(url: url)) }
        return view
    }
    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.onNavigate = onNavigate
        context.coordinator.error = $error
        if context.coordinator.revision != revision {
            context.coordinator.revision = revision
            view.load(URLRequest(url: url))
        }
    }
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var onNavigate: (URL, String?) -> Void
        var error: Binding<String>
        var revision = 0
        init(error: Binding<String>, onNavigate: @escaping (URL, String?) -> Void) { self.error = error; self.onNavigate = onNavigate }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            error.wrappedValue = ""
            if let url = webView.url { onNavigate(url, webView.title) }
        }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError failure: Error) { failed(failure) }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError failure: Error) { failed(failure) }
        private func failed(_ failure: Error) {
            guard (failure as NSError).code != NSURLErrorCancelled else { return }
            error.wrappedValue = failure.localizedDescription
        }
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            guard let url = action.request.url, let scheme = url.scheme?.lowercased(),
                  ["http", "https", "about", "blob"].contains(scheme) else {
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if action.targetFrame == nil, let scheme = action.request.url?.scheme?.lowercased(),
               ["http", "https"].contains(scheme) { webView.load(action.request) }
            return nil
        }
    }
}
