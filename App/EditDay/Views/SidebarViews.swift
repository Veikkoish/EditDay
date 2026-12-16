import EditDayPipeline
import SwiftUI

struct ProjectRow: View {
    let project: ProjectListing
    let selected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: "film").foregroundStyle(selected ? Color.accentColor : Color.secondary)
                Text(project.title).font(.system(size: 13, weight: selected ? .semibold : .regular)).lineLimit(1)
            }
            Text("v\(project.version) · \(project.modified.formatted(date: .abbreviated, time: .shortened))")
                .font(.system(size: 10)).foregroundStyle(.secondary)
                .padding(.leading, 23)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(selected ? Color.accentColor.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 7))
        .contentShape(Rectangle())
    }
}

/// Project library. `scrollable` is off in snapshots.
struct SidebarContent: View {
    let projects: [ProjectListing]
    let selectedPath: String?
    var scrollable = true
    var onOpen: (ProjectListing) -> Void = { _ in }
    var onNew: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Projects").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                .padding(.horizontal, 8)
            if scrollable {
                ScrollView { rows }
            } else {
                rows
                Spacer(minLength: 0)
            }
            Button(action: onNew) {
                Label("New Project", systemImage: "plus").font(.system(size: 12))
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 8)
            Text("Drop or paste videos, a script or images to import.")
                .font(.system(size: 10)).foregroundStyle(.tertiary)
                .padding(.horizontal, 8)
        }
        .padding(.horizontal, 6).padding(.vertical, 10)
    }

    private var rows: some View {
        VStack(spacing: 2) {
            ForEach(projects) { project in
                Button {
                    onOpen(project)
                } label: {
                    ProjectRow(project: project, selected: project.path == selectedPath)
                }
                .buttonStyle(.plain)
            }
        }
    }
}
