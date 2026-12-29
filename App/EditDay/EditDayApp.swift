import AppKit
import EditDayCore
import SwiftUI

@main
enum Main {
    @MainActor
    static func main() {
        if SnapshotMode.isRequested {
            SnapshotMode.run()
        }
        // macOS restores the last saved window frame over `defaultSize`; drop it once so the taller default applies.
        let defaults = UserDefaults.standard
        if defaults.integer(forKey: "windowDefaultVersion") < 2 {
            defaults.removeObject(forKey: "NSWindow Frame main")
            defaults.set(2, forKey: "windowDefaultVersion")
        }
        EditDayApp.main()
    }
}

/// Asks before quitting throws something away.
@MainActor
final class QuitGuard: NSObject, NSApplicationDelegate {
    weak var app: AppModel?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let warning = app?.quitWarning else { return .terminateNow }
        // Closing the window quits too; bring it back, since the way to keep the work is in it.
        sender.windows.first { $0.identifier?.rawValue == "main" }?.makeKeyAndOrderFront(nil)
        let alert = NSAlert()
        alert.messageText = warning.title
        alert.informativeText = warning.message
        alert.addButton(withTitle: "Go Back")
        alert.addButton(withTitle: "Quit Anyway").hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) { RunningTools.stopAll() }
}

struct EditDayApp: App {
    @NSApplicationDelegateAdaptor private var quitGuard: QuitGuard
    @State private var app = AppModel()

    var body: some Scene {
        Window("EditDay", id: "main") {
            ContentView(app: app).environment(app)
                .onAppear { quitGuard.app = app }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: min(1512, NSScreen.main?.visibleFrame.width ?? 1512),
                     height: NSScreen.main?.visibleFrame.height ?? 1000)
        .commands { AppCommands(app: app) }
        Settings { SettingsView() }
    }
}

struct AppCommands: Commands {
    let app: AppModel

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About EditDay") {
                NSApp.orderFrontStandardAboutPanel(options: [.applicationName: "EditDay",
                    .credits: NSAttributedString(string: "A calm, local editor for talking-head videos.")])
            }
        }
        CommandGroup(replacing: .newItem) {
            Button("New Project…") { app.showNewProject = true }
                .keyboardShortcut("n")
            Button("Open Project…") { app.openProjectPicker() }.keyboardShortcut("o")
            Button("Import Footage…") { app.importFootagePicker() }.keyboardShortcut("i")
            Button("Media from Phone…") { app.inbox.show = true }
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
        CommandMenu("Timeline") {
            Button("Copy Overlays  ⌘C") { app.project?.timeline.copyOverlays() }
                .disabled(app.project?.timeline.canCopyOverlays != true)
            Button("Paste Overlays  ⌘V") { app.project?.timeline.pasteOverlays() }
                .disabled(app.project?.timeline.canPasteOverlays != true)
            Divider()
            item(.split)
            item(.freeze)
            item(.delete)
            item(.join)
            item(.duplicate)
            Button("Use This Frame as Cover") { app.project?.useFrameAsCover() }
                .disabled(app.project?.canUseFrameAsCover != true)
            item(.selectAll)
            item(.extendSelection)
            item(.trimStart)
            item(.trimEnd)
            Divider()
            item(.snap)
            item(.zoomIn)
            item(.zoomOut)
            item(.fit)
            item(.zoomSelection)
            Divider()
            item(.playPause)
            item(.reverse)
            item(.pause)
            item(.forward)
            item(.stepBack)
            item(.stepForward)
        }
        CommandGroup(after: .sidebar) {
            item(.toggleLibrary)
            Divider()
            item(.showTranscript)
            item(.showCaptions)
            item(.showMedia)
            item(.showAudio)
            item(.showText)
            item(.showColors)
            item(.showAgent)
            item(.showGraphics)
            item(.showMixer)
            item(.bypassGrades)
        }
        CommandGroup(replacing: .help) {
            item(.shortcutSheet)
        }
        CommandMenu("Project") {
            Button("Export…") { app.project?.showExport = true }
                .keyboardShortcut("r")
                .disabled(app.project == nil)
            Divider()
            Button("Edit in Style…") { app.project?.styles.open(.apply) }
                .disabled(app.project == nil || app.project?.workflowProgress != nil || app.importing)
            Button("Save as Style…") { app.project?.styles.open(.save) }
                .disabled(app.project?.content.timeline.segments.isEmpty != false)
        }
    }

    /// A menu item for one `Shortcuts` entry. Only real key equivalents (⌘/⌥ combos) are bound; single keys
    /// show their key in the title and are handled by `KeyMonitor`, so they never fire while typing.
    private func item(_ action: ShortcutAction) -> some View {
        let shortcut = Shortcuts.item(action)
        return Button(shortcut.menuTitle) { Shortcuts.run(action, app: app) }
            .keyboardShortcut(shortcut.equivalent)
            .disabled(!Shortcuts.enabled(action, app: app))
    }
}
