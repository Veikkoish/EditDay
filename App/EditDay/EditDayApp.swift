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
            ContentView(app: app)
        }
        .commands { AppCommands(app: app) }
    }
}

struct AppCommands: Commands {
    let app: AppModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Project…") { app.showNewProject = true }
                .keyboardShortcut("n")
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
            Button("Render") { app.project?.render() }
                .keyboardShortcut("r")
                .disabled(app.project == nil || app.project?.renderProgress != nil)
        }
    }
}
