import SwiftUI

struct ArchivedWorkspacesPane: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: DeskModel
    @State private var selection: Set<UUID> = []
    @State private var confirmingRemoval = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "archivebox")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(DeskStyle.accent)
                    .frame(width: 42, height: 42)
                    .background(DeskStyle.raised, in: RoundedRectangle(cornerRadius: DeskRadius.card))
                VStack(alignment: .leading, spacing: 5) {
                    Text("Archived workspaces").font(DeskTypography.sheetTitle)
                    Text("Select workspaces to restore or remove.")
                        .font(DeskTypography.control).foregroundStyle(DeskStyle.muted)
                }
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .semibold))
                        .frame(width: 30, height: 30).contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(DeskStyle.muted)
                    .help("Close").accessibilityLabel("Close")
            }.padding(24)

            Rectangle().fill(DeskStyle.edge).frame(height: 1)
            if model.archivedProjects.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "archivebox").font(.system(size: 26, weight: .light))
                    Text("No archived workspaces").font(DeskTypography.controlLabel)
                }.foregroundStyle(DeskStyle.muted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(model.archivedProjects) { project in
                            let selected = selection.contains(project.id)
                            Button {
                                if selected { selection.remove(project.id) }
                                else { selection.insert(project.id) }
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: project.isRemote ? "network" : "folder")
                                        .font(.system(size: 14))
                                        .foregroundStyle(DeskStyle.muted)
                                        .frame(width: 32, height: 32)
                                        .background(DeskStyle.raised, in: RoundedRectangle(cornerRadius: DeskRadius.control))
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(project.name).font(DeskTypography.controlLabel).foregroundStyle(DeskStyle.accent)
                                        Text(project.isRemote ? project.host + ":" + project.path : project.path)
                                            .font(DeskTypography.small).foregroundStyle(DeskStyle.muted)
                                            .lineLimit(1).truncationMode(.middle)
                                    }
                                    Spacer(minLength: 8)
                                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 16))
                                        .foregroundStyle(selected ? DeskStyle.highlight : DeskStyle.muted.opacity(0.6))
                                }
                                .padding(.horizontal, 12).padding(.vertical, 10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(selected ? DeskStyle.highlight.opacity(0.12) : DeskStyle.surface,
                                            in: RoundedRectangle(cornerRadius: DeskRadius.card))
                                .overlay {
                                    RoundedRectangle(cornerRadius: DeskRadius.card)
                                        .strokeBorder(selected ? DeskStyle.highlight.opacity(0.4) : DeskStyle.edge, lineWidth: 0.5)
                                }
                                .contentShape(RoundedRectangle(cornerRadius: DeskRadius.card))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(project.name)
                            .accessibilityValue(selected ? "Selected" : "Not selected")
                        }
                    }.padding(16)
                }
            }
            Rectangle().fill(DeskStyle.edge).frame(height: 1)
            HStack(spacing: 10) {
                Text(selection.isEmpty ? "Select workspaces" : "\(selection.count) selected")
                    .font(DeskTypography.caption).foregroundStyle(DeskStyle.muted)
                Spacer()
                Button("Remove from desk", role: .destructive) { confirmingRemoval = true }
                    .buttonStyle(DeskButtonStyle()).disabled(selection.isEmpty)
                Button("Restore") {
                    for project in model.archivedProjects where selection.contains(project.id) {
                        model.setArchived(project, archived: false)
                    }
                    selection.removeAll()
                }.buttonStyle(DeskButtonStyle(prominent: true)).disabled(selection.isEmpty)
            }.padding(.horizontal, 24).padding(.vertical, 16)
        }
        .frame(width: 560, height: 430)
        .background(DeskStyle.background)
        .confirmationDialog("Remove selected workspaces from Research Desk?", isPresented: $confirmingRemoval) {
            Button("Remove from desk", role: .destructive) {
                for project in model.archivedProjects where selection.contains(project.id) { model.remove(project) }
                selection.removeAll()
            }
        } message: {
            Text("The workspace folders and their files will remain on disk.")
        }
    }
}
