import SwiftUI

struct LinkedRemoteFilePicker: View {
    let project: Project
    let choose: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        DeskFilePicker(host: project.host, initialPath: project.path, choose: { urls in
            if let url = urls.first { choose(url.path); dismiss() }
        }, cancel: { dismiss() })
    }
}
