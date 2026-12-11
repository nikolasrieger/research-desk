import SwiftUI
import AppKit

/// The suite of apps reachable from the sidebar header menu.
enum SuiteApp: String, CaseIterable, Identifiable {
    case researchDesk = "com.nrieger.researchdesk"
    case paperDaily = "com.nrieger.paperdaily.mac"
    case secureEditor = "com.secureeditor.app"
    var id: String { rawValue }
    var title: String {
        switch self { case .researchDesk: "Research Desk"; case .paperDaily: "PaperDaily"; case .secureEditor: "Secure Editor" }
    }
    static let current = SuiteApp.researchDesk

    func open() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: rawValue) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }
}

/// Wraps an app's header so clicking it opens a popover to switch apps. The header itself is drawn untouched.
struct AppSwitcherMenu<Content: View>: View {
    @ViewBuilder let label: Content
    @State private var open = false
    var body: some View {
        Button { open.toggle() } label: { label }
            .buttonStyle(.plain)
            .help("Switch app")
            .popover(isPresented: $open, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(SuiteApp.allCases) { app in
                        Button {
                            open = false
                            if app != .current { app.open() }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "checkmark").opacity(app == .current ? 1 : 0).frame(width: 14)
                                Text(app.title)
                                Spacer(minLength: 0)
                            }.padding(.horizontal, 10).padding(.vertical, 6).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }.padding(6).frame(width: 190)
            }
    }
}
