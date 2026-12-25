import SwiftUI
import AppKit

@MainActor final class CopyFeedback: ObservableObject {
    @Published private(set) var copied = false
    private var reset: Task<Void, Never>?

    func succeeded() {
        reset?.cancel()
        copied = true
        reset = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            self?.copied = false
        }
    }
    func clear() {
        reset?.cancel(); reset = nil
        copied = false
    }
}

/// Shared clipboard feedback; each button owns its own two-second confirmation.
struct DeskCopyButton: View {
    let text: String
    var title: String? = nil
    var hint = "Copy"
    var accessibilityName = "Copy"
    var iconFrame: CGFloat? = nil
    @StateObject private var feedback = CopyFeedback()

    var body: some View {
        Button {
            feedback.clear()
            NSPasteboard.general.clearContents()
            if NSPasteboard.general.setString(text, forType: .string) { feedback.succeeded() }
        } label: {
            if let title { Label(title, systemImage: feedback.copied ? "checkmark" : "doc.on.doc") }
            else { Image(systemName: feedback.copied ? "checkmark" : "doc.on.doc").frame(width: iconFrame, height: iconFrame) }
        }
        .help(feedback.copied ? "Copied" : hint)
        .accessibilityLabel(feedback.copied ? "Copied" : accessibilityName)
        .onChange(of: text) { _, _ in feedback.clear() }
    }
}
