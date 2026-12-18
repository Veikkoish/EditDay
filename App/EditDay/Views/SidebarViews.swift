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
            if project.unavailable == true {
                Text("Unavailable · Reconnect the drive or reopen the folder.").font(.caption)
                Text(project.path).font(.caption2).textSelection(.enabled)
            } else {
            Text("v\(project.version) · \(project.modified.formatted(date: .abbreviated, time: .shortened))")
                .font(.system(size: 10)).foregroundStyle(.secondary)
                .padding(.leading, 23)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(selected ? Color.accentColor.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 7))
        .contentShape(Rectangle())
    }
}

/// Project library. `scrollable` is off in snapshots.
struct SidebarContent: View {
    @Environment(AppModel.self) private var app: AppModel?
    let projects: [ProjectListing]
    let selectedPath: String?
    var scrollable = true
    var onOpen: (ProjectListing) -> Void = { _ in }
    var onNew: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Text("Projects").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button { app?.openProjectPicker() } label: { Label("Open…", systemImage: "folder") }
                    .accessibilityLabel("Open Project…")
                Button(action: onNew) { Label("New", systemImage: "plus") }
                    .accessibilityLabel("New Project")
            }
            .font(.system(size: 12))
            .buttonStyle(.plain)
            .padding(.horizontal, 8)
            if scrollable {
                ScrollView { rows }
            } else {
                Color.clear.overlay(alignment: .top) { rows.fixedSize(horizontal: false, vertical: true) }.clipped()
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 8)
    }

    private var rows: some View {
        VStack(spacing: 2) {
            if let warning = app?.libraryWarning { Text(warning).font(.caption) }
            ForEach(projects) { project in
                Button {
                    onOpen(project)
                } label: {
                    ProjectRow(project: project, selected: project.path == selectedPath)
                }
                .buttonStyle(.plain)
                .disabled(project.unavailable == true)
                .help(project.path)
            }
            if projects.isEmpty {
                Text("Drop or paste videos, a script or images to import.")
                    .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 8)
            }
        }
    }
}

struct ImportFootageButton: View {
    @Environment(AppModel.self) private var app: AppModel?

    var body: some View {
        Button { app?.importFootagePicker() } label: {
            Label("Import Footage…", systemImage: "square.and.arrow.down")
        }
        .disabled(app?.importing == true)
    }
}
