import SwiftUI

struct DeskErrorText {
    let details: String
    let summary: String
    let hasDetails: Bool
    init(_ message: String) {
        let clean = message
            .replacingOccurrences(of: #"\x1B\][^\x07]*(?:\x07|\x1B\\)"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\x1B\[[0-?]*[ -/]*[@-~]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        details = clean
        let lines = clean.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let technical = clean.contains("Traceback (most recent call last)") || clean.hasPrefix("{") || clean.hasPrefix("<")
        let candidate: String
        if clean.contains("Traceback (most recent call last)") {
            candidate = lines.last(where: { $0.range(of: #"^[A-Za-z.]+(?:Error|Exception):"#, options: .regularExpression) != nil }) ?? "The operation could not be completed."
        } else if technical { candidate = "The operation could not be completed." }
        else { candidate = lines.first ?? "The operation could not be completed." }
        hasDetails = technical || clean.count > 240 || lines.count > 1
        summary = hasDetails ? String(candidate.prefix(240)) + (candidate.count > 240 ? "…" : "") : clean
    }
}

struct DeskErrorBanner: View {
    let message: String
    var title = "Something went wrong"
    var onDismiss: (() -> Void)? = nil
    var body: some View {
        DeskErrorMessage(message: message, title: title, onDismiss: onDismiss)
    }
}

struct DeskErrorMessage: View {
    let message: String
    let title: String
    var onDismiss: (() -> Void)? = nil
    var floating = false
    @State private var dismissed = false
    @State private var showDetails = false
    private var text: DeskErrorText { DeskErrorText(message) }

    var body: some View {
        Group {
            if !message.isEmpty && !dismissed {
                HStack(alignment: .center, spacing: 8) {
                    Image(systemName: "exclamationmark.circle")
                        .font(.system(size: 12)).foregroundStyle(.orange.opacity(0.85)).accessibilityHidden(true)
                    Button { showDetails = true } label: {
                        Text(text.summary).font(.system(size: 11)).foregroundStyle(DeskStyle.accent)
                            .lineLimit(2).multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain).help("Show error details")
                        .accessibilityLabel(title + ": " + text.summary)
                        .popover(isPresented: $showDetails, arrowEdge: .bottom) { details }
                    Button { dismissed = true; showDetails = false; onDismiss?() } label: {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .medium))
                            .frame(width: 20, height: 20).contentShape(Rectangle())
                    }.buttonStyle(.plain).foregroundStyle(DeskStyle.muted)
                        .help("Dismiss error").accessibilityLabel("Dismiss error")
                }
                .padding(.horizontal, 10).padding(.vertical, 8)
                .background(floating ? DeskStyle.raised : DeskStyle.surface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.white.opacity(0.07), lineWidth: 0.5) }
                .shadow(color: .black.opacity(floating ? 0.18 : 0), radius: 8, y: 3)
            }
        }
        .onChange(of: message) { _, _ in dismissed = false; showDetails = false }
    }
    private var details: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(title).font(DeskTypography.sectionTitle)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text.details, forType: .string)
                } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(DeskButtonStyle(compact: true))
                    .help("Copy error details").accessibilityLabel("Copy error details")
            }
            ScrollView {
                Text(text.details).font(DeskTypography.codeSmall).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 240)
        }.padding(16).frame(width: 380).background(DeskStyle.surface)
    }
}
