import EditDayPipeline
import SwiftUI

struct ProjectRow: View {
    let project: ProjectListing
    let selected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: "film").foregroundStyle(selected ? Surface.accent : Color.secondary)
                Text(project.title).font(.system(size: 13, weight: selected ? .semibold : .regular)).lineLimit(1)
            }
            if project.unavailable == true {
                Text("Unavailable · Reconnect the drive or reopen the folder.").font(.caption)
                Text(project.path).font(.caption2).textSelection(.enabled)
            } else {
                Text(project.restorable == nil ? "v\(project.version) · \(project.modified.formatted(date: .abbreviated, time: .shortened))"
                    : "Damaged · Open to restore it")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
                    .padding(.leading, 23)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(selected ? Surface.accent.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 7))
        .contentShape(Rectangle())
    }
}

/// Project library. `scrollable` is off in snapshots.
struct SidebarContent: View {
    @Environment(AppModel.self) private var app: AppModel?
    let projects: [ProjectListing]
    var archives: [ArchivedProject] = []
    let selectedPath: String?
    @State private var archiveTarget: ProjectListing?
    @State private var unpackTarget: ArchivedProject?
    @State private var renameTarget: ProjectListing?
    @State private var deleteTarget: ProjectListing?
    @State private var title = ""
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
        .alert("Rename Project", isPresented: Binding(get: { renameTarget != nil }, set: { if !$0 { renameTarget = nil } }), presenting: renameTarget) { target in
            TextField("Project title", text: $title)
            Button("Rename") { app?.manage(target, action: .rename(title)) }
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Cancel", role: .cancel) {}
        }
        .alert("Move project folder to Trash?", isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } }), presenting: deleteTarget) { target in
            Button("Move to Trash", role: .destructive) { app?.manage(target, action: .delete) }
            Button("Cancel", role: .cancel) {}
        } message: { target in Text("The entire folder, including its media, will move to Trash.\n" + target.path) }
        .alert("Archive project?", isPresented: Binding(get: { archiveTarget != nil }, set: { if !$0 { archiveTarget = nil } }), presenting: archiveTarget) { target in
            Button("Archive") { app?.archive(target) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The footage is compressed again, still at full resolution but with slightly less detail, and the project is packed into one file you can restore here. "
                + "The original then moves to the Trash. The space is free once you empty it.")
        }
        .alert("Restore project?", isPresented: Binding(get: { unpackTarget != nil }, set: { if !$0 { unpackTarget = nil } }), presenting: unpackTarget) { target in
            Button("Restore") { app?.unpack(target) }
            Button("Cancel", role: .cancel) {}
        } message: { target in Text("“\(target.title)” is unpacked and opened. The archive is kept.") }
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
                .contextMenu {
                    if project.restorable == nil {
                        Button("Rename…") { title = project.title; renameTarget = project }
                        Button("Duplicate") { app?.manage(project, action: .duplicate) }
                        Button("Archive…") { archiveTarget = project }.disabled(app?.archiving != nil)
                        Button("Delete…", role: .destructive) { deleteTarget = project }
                    } else {
                        Button("Restore…") { onOpen(project) }
                    }
                }
                .disabled(project.unavailable == true)
                .help(project.path)
                .accessibilityIdentifier("project-\(project.title)")
            }
            if projects.isEmpty {
                Text("Drop or paste videos, a script or images to import.")
                    .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 8)
            }
            if !archives.isEmpty { archived }
        }
    }

    @ViewBuilder private var archived: some View {
        Text("Archived").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8).padding(.top, 16)
        ForEach(archives) { archive in
            Button { unpackTarget = archive } label: { ArchiveRow(archive: archive) }
                .buttonStyle(.plain)
                .contextMenu {
                    Button("Restore…") { unpackTarget = archive }
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([archive.file]) }
                }
                .disabled(app?.restoringArchive != nil)
                .help("Restore “\(archive.title)”")
                .accessibilityIdentifier("archive-\(archive.title)")
        }
    }
}

struct ArchiveRow: View {
    let archive: ArchivedProject

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "archivebox")
            VStack(alignment: .leading, spacing: 4) {
                Text(archive.title).font(.callout).lineLimit(1)
                Text("\(archive.bytes.formatted(.byteCount(style: .file))) · \(archive.archived.formatted(date: .abbreviated, time: .omitted))")
                    .font(.caption)
            }
        }
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8).padding(.vertical, 4)
        .contentShape(Rectangle())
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
