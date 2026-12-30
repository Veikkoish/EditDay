import AppKit
import EditDayCore
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Bindable var app: AppModel
    @State private var keys = KeyMonitor()
    @AppStorage("didReadQuickStart") private var guideRead = false
    @State private var showSetup = false

    var body: some View {
        GeometryReader { geo in
            let windowWidth = Double(geo.size.width), windowHeight = Double(geo.size.height)
            let layout = EditorLayout.widths(window: windowWidth, libraryOpen: app.libraryOpen,
                                             format: app.project?.content.inputs.project.format ?? .vertical1080)
            VStack(spacing: 0) {
                AppHeader(title: app.project?.title ?? "EditDay", project: app.project, work: app.work.items)
                Divider()
                if let project = app.project {
                    HStack(spacing: 0) {
                        if layout.mode == .column {
                            LibraryColumn(app: app, collapsible: true).frame(width: layout.rail)
                        } else {
                            LibraryRail(app: app).frame(width: layout.rail)
                        }
                        Divider()
                        workArea(project, layout: layout, windowHeight: windowHeight)
                    }
                    .overlay(alignment: .topLeading) { drawer(layout) }
                } else {
                    HStack(spacing: 0) {
                        LibraryColumn(app: app, collapsible: false).frame(width: CGFloat(EditorLayout.libraryWidth))
                        Divider()
                        empty
                    }
                }
            }
        }
        .frame(minWidth: CGFloat(EditorLayout.minWindowWidth), minHeight: CGFloat(EditorLayout.minWindowHeight))
        .background(Surface.canvas)
        .tint(Surface.accent)
        .ignoresSafeArea(.container, edges: .top)
        .dropDestination(for: URL.self) { urls, _ in
            app.importFiles(urls)
            return true
        }
        .navigationTitle(app.project?.title ?? "EditDay")
        .task {
            keys.install(app: app)
            await app.start()
            app.inbox.start(work: app.work) { await app.refreshLibrary() }
        }
        .onDisappear { keys.remove() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await app.refreshLibrary() }
            app.inbox.activated()
        }
        .sheet(isPresented: $app.showNewProject) { NewProjectSheet { app.newProject(name: $0, format: $1, language: $2) } }
        .alert("“\(app.restoreTarget?.title ?? "")” is damaged",
               isPresented: Binding(get: { app.restoreTarget != nil }, set: { if !$0 { app.restoreTarget = nil } }), presenting: app.restoreTarget) { target in
            Button("Restore") { app.restore(target) }
            Button("Cancel", role: .cancel) {}
        } message: { target in
            Text("Its project file can't be read. Restore the last saved version (v\(target.version))? The damaged file is kept in the project folder.")
        }
        .sheet(isPresented: $app.showShortcuts) { ShortcutSheet { app.showShortcuts = false } }
        .sheet(isPresented: $showSetup) { SetupDefaultsView() }
        .sheet(isPresented: Bindable(app.inbox).show) { InboxSheet(inbox: app.inbox, projects: app.projects) }
        .overlay(alignment: .topLeading) {
            if !guideRead {
                QuickStartGuide(dismiss: { guideRead = true }, setup: {
                    guideRead = true
                    showSetup = true
                })
                .padding(.leading, 60).padding(.top, 60)
            }
        }
        .alert("Project Archived", isPresented: Binding(get: { app.archiveReport != nil }, set: { if !$0 { app.archiveReport = nil } }), presenting: app.archiveReport) { _ in
            Button("OK") {}
        } message: { Text($0) }
        .overlay(alignment: .topTrailing) {
            if let message = app.project?.errorMessage ?? app.errorMessage {
                ErrorToast(message: message) {
                    app.errorMessage = nil
                    app.project?.errorMessage = nil
                }.padding(16).padding(.top, 48)
            }
        }
    }

    /// Left panel | preview | inspector above the timeline. The minimums are `EditorLayout`'s, so the window
    /// minimum is provably wide and tall enough for them.
    private func workArea(_ project: ProjectModel, layout: EditorLayout.Widths, windowHeight: Double) -> some View {
        let format = project.content.inputs.project.format
        let heights = EditorLayout.timelineHeights(window: windowHeight, audioRows: project.timeline.audioRows.count)
        return VSplitView {
            HSplitView {
                LeftPanelSplit(model: project)
                    .frame(minWidth: CGFloat(EditorLayout.leftMin), idealWidth: CGFloat(layout.left),
                           maxWidth: .infinity, maxHeight: .infinity)
                    .layoutPriority(1)
                    .background(SplitWidths(shape: format.aspect, left: layout.left, preview: layout.preview))
                    .background(Surface.panel)
                    .uiTestID("left-panel")
                PreviewColumn(model: project)
                    .frame(minWidth: CGFloat(EditorLayout.previewMin), idealWidth: CGFloat(layout.preview),
                           maxWidth: CGFloat(EditorLayout.previewMax(format)), maxHeight: .infinity)
                    .background(Surface.panel)
                    .uiTestID("preview-column")
                InspectorView(model: project)
                    .frame(minWidth: CGFloat(EditorLayout.inspectorMin), idealWidth: CGFloat(layout.inspector),
                           maxWidth: CGFloat(EditorLayout.inspectorMax), maxHeight: .infinity)
                    .background(Surface.panel)
                    .uiTestID("inspector")
            }
            .frame(minHeight: CGFloat(EditorLayout.topMinHeight))
            TimelinePanel(model: project, heights: heights).uiTestID("timeline")
        }
        .id(project.directory.path)
        .sheet(isPresented: Bindable(project).showExport) { ExportSheet(model: project) }
        .modifier(StyleSheets(model: project.styles, project: project.content.inputs.project))
    }

    /// Below `EditorLayout.columnBreakpoint` an open library floats over the left panel.
    @ViewBuilder private func drawer(_ layout: EditorLayout.Widths) -> some View {
        if layout.mode == .drawer {
            ZStack(alignment: .leading) {
                Color.black.opacity(0.3)
                    .contentShape(Rectangle())
                    .onTapGesture { app.setLibrary(open: false) }
                    .padding(.leading, CGFloat(layout.rail))
                LibraryColumn(app: app, collapsible: true, closeOnOpen: true)
                    .frame(width: CGFloat(layout.drawer))
                    .background(Surface.panel)
                    .overlay(alignment: .trailing) { Divider() }
                    .shadow(color: .black.opacity(0.4), radius: 12, x: 4)
                    .padding(.leading, CGFloat(layout.rail) + 1)
            }
            .transition(.move(edge: .leading))
        }
    }

    private var empty: some View {
        VStack(spacing: 12) {
            Image(systemName: "film.stack").font(.system(size: 48)).foregroundStyle(.secondary)
            ImportFootageButton()
            Text("No project open").font(.title2)
            Text("Drop a video here, or create a project with ⌘N.").foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .uiTestID("empty-state")
    }
}

extension View {
    /// Stable identifier for XCUITest and agent-driven checks; keeps children reachable.
    func uiTestID(_ id: String) -> some View {
        accessibilityElement(children: .contain).accessibilityIdentifier(id)
    }
}
