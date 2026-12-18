import AppKit
import SwiftUI

@main
enum Main {
    @MainActor
    static func main() {
        if SnapshotMode.isRequested {
            SnapshotMode.run()
        }
        EditDayApp.main()
    }
}

struct EditDayApp: App {
    @State private var app = AppModel()

    var body: some Scene {
        Window("EditDay", id: "main") {
            ContentView(app: app).environment(app)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1512, height: min(1000, NSScreen.main?.visibleFrame.height ?? 1000))
        .commands { AppCommands(app: app) }
    }
}

struct AppCommands: Commands {
    let app: AppModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Project…") { app.showNewProject = true }
                .keyboardShortcut("n")
            Button("Open Project…") { app.openProjectPicker() }.keyboardShortcut("o")
            Button("Import Footage…") { app.importFootagePicker() }.keyboardShortcut("i")
        }
        CommandGroup(replacing: .undoRedo) {
            Button("Undo") {
                if KeyMonitor.isEditingText {
                    NSApp.sendAction(Selector(("undo:")), to: nil, from: nil)
                } else {
                    app.project?.undo()
                }
            }
            .keyboardShortcut("z")
            Button("Redo") {
                if KeyMonitor.isEditingText {
                    NSApp.sendAction(Selector(("redo:")), to: nil, from: nil)
                } else {
                    app.project?.redo()
                }
            }
            .keyboardShortcut("z", modifiers: [.command, .shift])
        }
        CommandMenu("Project") {
            Button("Export…") { app.project?.showExport = true }
                .keyboardShortcut("r")
                .disabled(app.project == nil)
        }
    }
}
