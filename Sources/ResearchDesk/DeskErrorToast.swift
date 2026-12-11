import SwiftUI

struct DeskErrorToast: View {
    let message: String
    let title: String
    var onDismiss: (() -> Void)? = nil
    var body: some View {
        DeskErrorMessage(message: message, title: title, onDismiss: onDismiss, floating: true)
    }
}
