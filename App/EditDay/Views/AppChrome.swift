import EditDayCore
import EditDayPipeline
import SwiftUI

/// The strip across the top of the window, standing in for the title bar: project name beside the traffic lights,
/// then status, file actions and Export.
struct AppHeader: View {
    static let height = CGFloat(EditorLayout.headerHeight)
    let title: String
    var project: ProjectModel?
    /// App-wide work (importing); the project's own is added to it.
    var work: [WorkItem] = []
    @Environment(AppModel.self) private var app: AppModel?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(labels: true)
            row(labels: false)
        }
        .padding(.leading, 84).padding(.trailing, 12)
        .frame(height: Self.height)
        .background(Color.clear.contentShape(Rectangle()).gesture(WindowDragGesture()))
    }

    private var working: [WorkItem] { work + (project?.activeWork ?? []) + BlenderJobsModel.shared.items }

    private func row(labels: Bool) -> some View {
        HStack(spacing: 10) {
            Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                .frame(minWidth: 80, alignment: .leading)
                .accessibilityIdentifier("project-title")
            if let project { PanelButtons(panels: project.panels, compact: !labels) }
            Spacer(minLength: 8)
            if labels {
                Button("Open Project…", systemImage: "folder") { app?.openProjectPicker() }.labelStyle(.titleAndIcon)
                ImportFootageButton().labelStyle(.titleAndIcon)
            } else {
                Button("Open Project…", systemImage: "folder") { app?.openProjectPicker() }
                    .labelStyle(.iconOnly).help("Open Project… (⌘O)")
                ImportFootageButton().labelStyle(.iconOnly).help("Import Footage… (⌘I)")
            }
            WorkIndicator(items: working, compact: !labels) { item in
                if project?.cancelWork(item.id) != true, app?.work.cancel(item.id) != true { BlenderJobsModel.shared.cancel(item.id) }
            }
            if let project {
                if working.isEmpty, let status = project.statusLine {
                    if let file = project.exportedFile, status == ProjectModel.exported(file) {
                        Button { project.revealExport(file) } label: { Text(status).font(.caption).lineLimit(1).frame(maxWidth: 140) }
                            .buttonStyle(.plain).foregroundStyle(.green).pointerStyle(.link)
                            .help("Show \(file.lastPathComponent) in Finder").accessibilityIdentifier("reveal-export")
                    } else {
                        Text(status).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            .frame(maxWidth: 140).help(status)
                    }
                }
                StatusChip(model: project, compact: !labels)
                Button("Export", systemImage: "square.and.arrow.up") { project.showExport = true }
                    .labelStyle(.iconOnly).help("Export the final video (⌘R)")
                    .accessibilityIdentifier("open-export")
            }
        }
        .controlSize(.large)
    }
}

/// The 44pt icon rail that stands for a collapsed library.
struct LibraryRail: View {
    var app: AppModel?

    var body: some View {
        VStack(spacing: 6) {
            ToolbarButton("sidebar.left", help: "Show library (⌘0)") { app?.toggleLibrary() }
            ToolbarButton("plus", help: "New Project… (⌘N)") { app?.showNewProject = true }
            ToolbarButton("folder", help: "Open Project… (⌘O)") { app?.openProjectPicker() }
            if let inbox = app?.inbox, inbox.connected {
                ToolbarButton("iphone", help: inbox.count == 0 ? "Media from Phone" : "Media from Phone: \(inbox.count) not here yet",
                              active: inbox.count > 0) { inbox.show = true }
            }
            Spacer(minLength: 0)
        }
        .padding(.top, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Surface.canvas)
    }
}

/// The project library as a split column or overlay drawer.
struct LibraryColumn: View {
    @Bindable var app: AppModel
    /// Whether the column can be hidden again (it cannot while no project is open).
    let collapsible: Bool
    /// Close the library after opening a project (the overlay drawer does; the split column stays).
    var closeOnOpen = false

    var body: some View {
        VStack(spacing: 0) {
            if collapsible {
                HStack {
                    ToolbarButton("sidebar.left", help: "Hide library (⌘0)", active: true) { app.setLibrary(open: false) }
                    Spacer()
                }
                .padding(.horizontal, 6).padding(.top, 8)
            }
            SidebarContent(projects: app.projects, archives: app.archives, selectedPath: app.project?.directory.path,
                           onOpen: {
                               app.open(URL(fileURLWithPath: $0.path, isDirectory: true))
                               if closeOnOpen { app.setLibrary(open: false) }
                           },
                           onNew: { app.showNewProject = true })
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Surface.canvas)
    }
}
