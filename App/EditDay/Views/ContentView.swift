import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Bindable var app: AppModel
    @State private var keys = KeyMonitor()
    @State private var newName = ""

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                WindowTitle(title: app.project?.title ?? "EditDay")
                Divider()
                VSplitView {
                    SidebarContent(projects: app.projects, selectedPath: app.project?.directory.path,
                                   onOpen: { app.open(URL(fileURLWithPath: $0.path, isDirectory: true)) },
                                   onNew: { app.showNewProject = true })
                        .frame(minHeight: 116, idealHeight: 420, maxHeight: .infinity)
                    if let project = app.project {
                        InspectorView(model: project)
                            .id(project.directory.path)
                            .frame(minHeight: 280, idealHeight: 640, maxHeight: .infinity)
                    }
                }
            }
            .frame(minWidth: 276, idealWidth: 334, maxWidth: 420)
            .ignoresSafeArea(.container, edges: .top)
            detail
                .ignoresSafeArea(.container, edges: .top)
                .layoutPriority(1)
        }
        .frame(minWidth: 1080, minHeight: 640)
        .ignoresSafeArea(.container, edges: .top)
        .dropDestination(for: URL.self) { urls, _ in
            app.importFiles(urls)
            return true
        }
        .navigationTitle(app.project?.title ?? "EditDay")
        .task {
            keys.install(app: app)
            await app.start()
        }
        .onDisappear { keys.remove() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await app.refreshLibrary() }
        }
        .alert("New Project", isPresented: $app.showNewProject) {
            TextField("Name", text: $newName)
            Button("Create") {
                app.newProject(name: newName)
                newName = ""
            }
            Button("Cancel", role: .cancel) { newName = "" }
        }
        .alert("EditDay", isPresented: errorShown) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(app.project?.errorMessage ?? app.errorMessage ?? "")
        }
    }

    private var errorShown: Binding<Bool> {
        Binding {
            app.errorMessage != nil || app.project?.errorMessage != nil
        } set: { shown in
            if !shown {
                app.errorMessage = nil
                app.project?.errorMessage = nil
            }
        }
    }

    @ViewBuilder private var detail: some View {
        if let project = app.project {
            VSplitView {
                HSplitView {
                    VStack(spacing: 0) {
                        header
                        Divider()
                        EditorView(model: project)
                    }
                    .frame(minWidth: 420, idealWidth: 790, maxWidth: .infinity, maxHeight: .infinity)
                    .ignoresSafeArea(.container, edges: .top)
                    .layoutPriority(1)
                    PreviewColumn(model: project)
                        .frame(minWidth: 300, idealWidth: 388, maxWidth: 640, maxHeight: .infinity)
                        .ignoresSafeArea(.container, edges: .top)
                }
                .frame(minHeight: 320)
                TimelinePanel(model: project)
            }
            .id(project.directory.path)
            .sheet(isPresented: Bindable(project).showExport) { ExportSheet(model: project) }
        } else {
            VStack(spacing: 0) {
            header
            VStack(spacing: 12) {
                Image(systemName: "film.stack").font(.system(size: 48)).foregroundStyle(.secondary)
                ImportFootageButton()
                Text("No project open").font(.title2)
                Text("Drop a video here, or create a project with ⌘N.").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    /// Stands in for the toolbar. It ends where the preview column starts, so the phone gets the top right corner.
    private var header: some View {
        ViewThatFits(in: .horizontal) {
            headerItems(labels: true)
            headerItems(labels: false)
        }
        .padding(.horizontal, 12)
        .frame(height: WindowTitle.height)
        .background(Color.clear.contentShape(Rectangle()).gesture(WindowDragGesture()))
    }

    private func headerItems(labels: Bool) -> some View {
        HStack(spacing: 10) {
            Spacer(minLength: 0)
            Group {
                if labels {
                    Button("Open Project…", systemImage: "folder") { app.openProjectPicker() }
                        .labelStyle(.titleAndIcon)
                    ImportFootageButton().labelStyle(.titleAndIcon)
                } else {
                    Button("Open Project…", systemImage: "folder") { app.openProjectPicker() }
                        .labelStyle(.iconOnly).help("Open Project… (⌘O)")
                    ImportFootageButton().labelStyle(.iconOnly).help("Import Footage… (⌘I)")
                }
            }
            if app.importing {
                ProgressView().controlSize(.small).help("Importing…")
            }
            if let project = app.project {
                if let progress = project.renderProgress {
                    ProgressView(value: progress).frame(width: 110)
                    Text(progress.formatted(.percent.precision(.fractionLength(0))))
                        .font(.caption.monospacedDigit())
                } else if let status = project.statusLine {
                    Text(status).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        .frame(maxWidth: 140).help(status)
                }
                Group {
                Button("Undo", systemImage: "arrow.uturn.backward") { project.undo() }
                    .disabled(!project.historyState.canUndo)
                    .help("Undo the last change, by you or Claude (⌘Z)")
                Button("Redo", systemImage: "arrow.uturn.forward") { project.redo() }
                    .disabled(!project.historyState.canRedo)
                    .help("Redo (⇧⌘Z)")
                Button("Export", systemImage: "square.and.arrow.up") { project.showExport = true }
                    .help("Export the final video (⌘R)")
                }
                .labelStyle(.iconOnly)
            }
        }
        .controlSize(.large)
    }
}

/// Project name beside the traffic lights, in place of the system title bar.
struct WindowTitle: View {
    static let height: CGFloat = 48
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 13, weight: .semibold))
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 84).padding(.trailing, 10)
            .frame(height: Self.height)
            .contentShape(Rectangle())
            .gesture(WindowDragGesture())
    }
}
