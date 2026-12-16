import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Bindable var app: AppModel
    @State private var keys = KeyMonitor()
    @State private var newName = ""

    var body: some View {
        NavigationSplitView {
            SidebarContent(projects: app.projects, selectedPath: app.project?.directory.path,
                           onOpen: { app.open(URL(fileURLWithPath: $0.path, isDirectory: true)) },
                           onNew: { app.showNewProject = true })
                .navigationSplitViewColumnWidth(min: 190, ideal: 230)
        } detail: {
            detail
        }
        .frame(minWidth: 1080, minHeight: 640)
        .dropDestination(for: URL.self) { urls, _ in
            app.importFiles(urls)
            return true
        }
        .toolbar { toolbar }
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
            HSplitView {
                EditorView(model: project)
                    .frame(minWidth: 520, maxWidth: .infinity, maxHeight: .infinity)
                InspectorView(model: project)
                    .frame(minWidth: 240, idealWidth: 290, maxWidth: 420, maxHeight: .infinity)
            }
            .id(project.directory.path)
        } else {
            VStack(spacing: 12) {
                Image(systemName: "film.stack").font(.system(size: 48)).foregroundStyle(.secondary)
                Text("No project open").font(.title2)
                Text("Drop a video here, or create a project with ⌘N.").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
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
                }
                Button("Undo", systemImage: "arrow.uturn.backward") { project.undo() }
                    .disabled(!project.historyState.canUndo)
                    .help("Undo the last change, by you or Claude (⌘Z)")
                Button("Redo", systemImage: "arrow.uturn.forward") { project.redo() }
                    .disabled(!project.historyState.canRedo)
                    .help("Redo (⇧⌘Z)")
                Button("Render", systemImage: "square.and.arrow.up") { project.render() }
                    .disabled(project.renderProgress != nil)
                    .help("Render the final video (⌘R)")
            }
        }
    }
}
