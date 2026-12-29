import AppKit

/// Single-key editing shortcuts (space, J/K/L, H, N, Z, ?, ⌫, ⌘X, ⌘C, ⌘V, ⇧⌘R). Events pass through untouched while a text field
/// is being edited or a sheet/alert is up, so they never steal typing.
@MainActor
final class KeyMonitor {
    private var monitor: Any?

    func install(app: AppModel) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak app] event in
            let handled = MainActor.assumeIsolated {
                guard let app else { return false }
                return Self.handle(event, app: app)
            }
            return handled ? nil : event
        }
    }

    func remove() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    static var isEditingText: Bool {
        NSApp.keyWindow?.firstResponder is NSText
    }

    /// Text that can be selected but not edited, as in the agent's answers.
    private static func hasSelectedText(_ window: NSWindow) -> Bool {
        window.firstResponder?.validRequestor(forSendType: .string, returnType: nil) != nil
    }

    private static func handle(_ event: NSEvent, app: AppModel) -> Bool {
        guard let window = event.window, window === NSApp.mainWindow,
              window.attachedSheet == nil, NSApp.modalWindow == nil,
              !(window.firstResponder is NSText) else { return false }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let key = event.charactersIgnoringModifiers?.lowercased()
        if flags == .command, key == "v" {
            if let timeline = app.project?.timeline, timeline.canPaste {
                if !event.isARepeat { timeline.paste() }
                return true
            }
            return app.pasteFiles()
        }
        if flags == .command, key == "c" || key == "x", !hasSelectedText(window), let timeline = app.project?.timeline, timeline.canCopy {
            if !event.isARepeat { key == "c" ? timeline.copySelection() : timeline.cutSelection() }
            return true
        }
        if key == "?", flags.subtracting(.shift).isEmpty {
            if !event.isARepeat { Shortcuts.run(.shortcutSheet, app: app) }
            return true
        }
        guard let project = app.project, project.editingWord == nil, project.editingCaption == nil else { return false }
        let timeline = project.timeline
        if timeline.drag != nil && event.keyCode != 53 { return false }
        if flags == .command, key == "a" {
            if !event.isARepeat { timeline.selectAllInLane() }
            return true
        }
        if flags == .command, key == "d", timeline.duplicableGraphic != nil {
            if !event.isARepeat { timeline.duplicateSelection() }
            return true
        }
        if flags == .command, key == "j" {
            if !event.isARepeat { timeline.joinPictures() }
            return true
        }
        if flags == .command, key == "b" {
            if !event.isARepeat { timeline.split() }
            return true
        }
        if flags == .option, timeline.selected != nil, key == "[" || key == "]" {
            if !event.isARepeat { timeline.trim(key == "[" ? .start : .end) }
            return true
        }
        if flags == [.command, .shift], key == "r" {
            project.restoreSelection()
            return true
        }
        if flags == .shift, key == "z" {
            if !event.isARepeat { timeline.zoomToSelection() }
            return true
        }
        guard flags.isEmpty else { return false }
        switch event.keyCode {
        case 123, 124:
            timeline.step(event.keyCode == 123 ? -1 : 1)
            return true
        case 51, 117: // delete, forward delete
            if timeline.selectedKeyframe != nil {
                if !event.isARepeat { project.deleteSelectedKeyframe() }
                return true
            }
            if timeline.selected != nil {
                if !event.isARepeat { timeline.deleteSelection() }
                return true
            }
            guard project.selection != nil, project.bottomTab == .transcript else { return false }
            if !event.isARepeat { project.cutSelection() }
            return true
        case 53: // escape
            if timeline.selectedKeyframe != nil {
                timeline.selectedKeyframe = nil
                return true
            }
            if project.timeline.cancelDrag() { return true }
            if project.timeline.selected != nil {
                project.timeline.selected = nil
                return true
            }
            guard project.selection != nil else { return false }
            project.selection = nil
            return true
        default:
            break
        }
        switch key {
        case "i":
            switch timeline.selected {
            case .picture(let id):
                if !event.isARepeat { project.playback.pause(); project.insertZoomKeyframe(cutID: id) }
            case .graphic(let id):
                if !event.isARepeat { project.playback.pause(); project.insertOverlayKeyframe(id: id) }
            default: return false
            }
        case " ": if !event.isARepeat { project.playback.togglePlay() }
        case "j": project.playback.backward()
        case "k": project.playback.pause()
        case "l": project.playback.forward()
        case "n": if !event.isARepeat { timeline.snap.toggle() }
        case "h": if !event.isARepeat { timeline.toggleItemUnderPointer() }
        case "f": if !event.isARepeat, timeline.canFreeze { timeline.freezeFrame() }
        case "z": if !event.isARepeat { timeline.fit() }
        default: return false
        }
        return true
    }
}
