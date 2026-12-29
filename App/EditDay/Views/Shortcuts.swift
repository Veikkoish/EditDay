import SwiftUI

enum ShortcutAction: String, CaseIterable {
    case playPause, reverse, pause, forward, stepBack, stepForward
    case split, freeze, delete, join, trimStart, trimEnd, hide, restoreWords, duplicate
    case cut, copy, paste
    case selectAll, extendSelection
    case snap, zoomIn, zoomOut, fit, zoomSelection
    case undo, redo, export, shortcutSheet, toggleLibrary
    case showTranscript, showCaptions, showMedia, showAudio, showText, showColors, bypassGrades, showAgent, showGraphics, showMixer
}

enum ShortcutGroup: String, CaseIterable {
    case playback = "Playback", editing = "Editing", timeline = "Timeline", general = "General"
}

/// One keyboard action: the single source for the menus and the cheat sheet.
/// `equivalent` is a real menu key equivalent (⌘/⌥ combos). Single keys have none: `KeyMonitor` handles them,
/// so they cannot fire while a text field is being edited, and the menu shows the key in the title instead.
struct Shortcut: Identifiable {
    let action: ShortcutAction
    let group: ShortcutGroup
    let title: String
    /// Display text for the key, as the cheat sheet and menu titles show it.
    let keys: String
    var equivalent: KeyboardShortcut?

    var id: ShortcutAction { action }
    var menuTitle: String { equivalent == nil ? "\(title)  (\(keys))" : title }
}

enum Shortcuts {
    static let all: [Shortcut] = [
        .init(action: .playPause, group: .playback, title: "Play / Pause", keys: "Space"),
        .init(action: .reverse, group: .playback, title: "Play Backward (again: faster)", keys: "J"),
        .init(action: .pause, group: .playback, title: "Pause", keys: "K"),
        .init(action: .forward, group: .playback, title: "Play Forward (again: faster)", keys: "L"),
        .init(action: .stepBack, group: .playback, title: "Previous Frame", keys: "←"),
        .init(action: .stepForward, group: .playback, title: "Next Frame", keys: "→"),
        .init(action: .split, group: .editing, title: "Split at Playhead", keys: "⌘B",
              equivalent: .init("b", modifiers: .command)),
        .init(action: .freeze, group: .editing, title: "Freeze Frame at Playhead", keys: "F"),
        // No key equivalents: in a text field these keys are for the text.
        .init(action: .cut, group: .editing, title: "Cut Clips", keys: "⌘X"),
        .init(action: .copy, group: .editing, title: "Copy Clips", keys: "⌘C"),
        .init(action: .paste, group: .editing, title: "Paste at Playhead", keys: "⌘V"),
        .init(action: .delete, group: .editing, title: "Delete Selection", keys: "⌫"),
        .init(action: .join, group: .editing, title: "Join Selected Pictures", keys: "⌘J",
              equivalent: .init("j", modifiers: .command)),
        .init(action: .trimStart, group: .editing, title: "Trim Start to Playhead", keys: "⌥[",
              equivalent: .init("[", modifiers: .option)),
        .init(action: .trimEnd, group: .editing, title: "Trim End to Playhead", keys: "⌥]",
              equivalent: .init("]", modifiers: .option)),
        .init(action: .hide, group: .editing, title: "Hide / Show What Is Under the Pointer", keys: "H"),
        .init(action: .duplicate, group: .editing, title: "Duplicate Selected Graphic", keys: "⌘D",
              equivalent: .init("d", modifiers: .command)),
        .init(action: .restoreWords, group: .editing, title: "Restore Selected Words", keys: "⇧⌘R"),
        .init(action: .selectAll, group: .timeline, title: "Select All in Lane", keys: "⌘A"),
        .init(action: .extendSelection, group: .timeline, title: "Extend Selection in Lane", keys: "⇧-click"),
        .init(action: .snap, group: .timeline, title: "Toggle Snap", keys: "N"),
        .init(action: .zoomIn, group: .timeline, title: "Zoom In", keys: "⌘+",
              equivalent: .init("=", modifiers: .command)),
        .init(action: .zoomOut, group: .timeline, title: "Zoom Out", keys: "⌘−",
              equivalent: .init("-", modifiers: .command)),
        .init(action: .fit, group: .timeline, title: "Zoom to Fit", keys: "Z"),
        .init(action: .zoomSelection, group: .timeline, title: "Zoom to Selection", keys: "⇧Z"),
        .init(action: .undo, group: .general, title: "Undo", keys: "⌘Z"),
        .init(action: .redo, group: .general, title: "Redo", keys: "⇧⌘Z"),
        .init(action: .export, group: .general, title: "Export", keys: "⌘R"),
        .init(action: .toggleLibrary, group: .general, title: "Show / Hide Library", keys: "⌘0",
              equivalent: .init("0", modifiers: .command)),
        .init(action: .showTranscript, group: .general, title: "Show Transcript", keys: "⌘1",
              equivalent: .init("1", modifiers: .command)),
        .init(action: .showCaptions, group: .general, title: "Show Captions", keys: "⌘2",
              equivalent: .init("2", modifiers: .command)),
        .init(action: .showMedia, group: .general, title: "Show Media", keys: "⌘3",
              equivalent: .init("3", modifiers: .command)),
        .init(action: .showAudio, group: .general, title: "Show Audio", keys: "⌘4",
              equivalent: .init("4", modifiers: .command)),
        .init(action: .showText, group: .general, title: "Show Titles", keys: "⌘5",
              equivalent: .init("5", modifiers: .command)),
        .init(action: .showColors, group: .general, title: "Show / Hide Colors", keys: "⌘6",
              equivalent: .init("6", modifiers: .command)),
        .init(action: .bypassGrades, group: .general, title: "Show Without Grades", keys: "⇧⌘D",
              equivalent: .init("d", modifiers: [.command, .shift])),
        .init(action: .showAgent, group: .general, title: "Show / Hide Agent", keys: "⌘7",
              equivalent: .init("7", modifiers: .command)),
        .init(action: .showGraphics, group: .general, title: "Show / Hide Graphics", keys: "⌘8",
              equivalent: .init("8", modifiers: .command)),
        .init(action: .showMixer, group: .general, title: "Show / Hide Mixer", keys: "⌘9",
              equivalent: .init("9", modifiers: .command)),
        .init(action: .shortcutSheet, group: .general, title: "Keyboard Shortcuts", keys: "⌘/  or  ?",
              equivalent: .init("/", modifiers: .command)),
    ]

    static func item(_ action: ShortcutAction) -> Shortcut {
        guard let found = all.first(where: { $0.action == action }) else {
            preconditionFailure("Shortcuts.all is missing \(action)")
        }
        return found
    }

    static func items(in group: ShortcutGroup) -> [Shortcut] { all.filter { $0.group == group } }

    /// Runs a menu item or a key. Real key equivalents stay quiet while a text field has focus so typing is safe.
    @MainActor
    static func run(_ action: ShortcutAction, app: AppModel) {
        if action == .shortcutSheet { app.showShortcuts.toggle(); return }
        if action == .toggleLibrary { app.toggleLibrary(); return }
        guard let project = app.project else { return }
        let timeline = project.timeline
        // The chat has the focus while it is open; its key must still close it.
        if item(action).equivalent != nil, action != .showAgent, KeyMonitor.isEditingText { return }
        if action == .selectAll, KeyMonitor.isEditingText {
            NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil)
            return
        }
        switch action {
        case .playPause: project.playback.togglePlay()
        case .reverse: project.playback.backward()
        case .pause: project.playback.pause()
        case .forward: project.playback.forward()
        case .stepBack: timeline.step(-1)
        case .stepForward: timeline.step(1)
        case .split: timeline.split()
        case .freeze: timeline.freezeFrame()
        case .delete: timeline.deleteSelection()
        case .join: timeline.joinPictures()
        case .cut: timeline.cutSelection()
        case .copy: timeline.copySelection()
        case .paste: timeline.paste()
        case .duplicate: timeline.duplicateSelection()
        case .selectAll:
            // Text fields keep the standard Select All; otherwise it selects the focused lane.
            if KeyMonitor.isEditingText {
                NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil)
            } else {
                timeline.selectAllInLane()
            }
        case .extendSelection: break
        case .trimStart: timeline.trim(.start)
        case .trimEnd: timeline.trim(.end)
        case .hide: timeline.toggleItemUnderPointer()
        case .restoreWords: project.restoreSelection()
        case .snap: timeline.snap.toggle()
        case .zoomIn: timeline.zoomStep(1.75)
        case .zoomOut: timeline.zoomStep(1 / 1.75)
        case .fit: timeline.fit()
        case .zoomSelection: timeline.zoomToSelection()
        case .undo: project.undo()
        case .redo: project.redo()
        case .export: project.showExport = true
        case .showTranscript: project.bottomTab = .transcript
        case .showCaptions: project.bottomTab = .captions
        case .showMedia: project.mediaTab = .media
        case .showAudio: project.mediaTab = .audio
        case .showText: project.bottomTab = .text
        case .showColors: project.panels.toggle(.colors)
        case .bypassGrades: project.panels.show(.colors); project.color.bypass.toggle()
        case .showAgent: project.panels.toggle(.agent)
        case .showGraphics: project.panels.toggle(.graphics)
        case .showMixer: project.panels.toggle(.mixer)
        case .shortcutSheet, .toggleLibrary: break
        }
    }

    /// Whether the menu item can act right now.
    @MainActor
    static func enabled(_ action: ShortcutAction, app: AppModel) -> Bool {
        guard let project = app.project else { return action == .shortcutSheet || action == .toggleLibrary }
        let timeline = project.timeline
        switch action {
        case .split, .trimStart, .trimEnd, .delete: return timeline.drag == nil && !project.content.map.entries.isEmpty
        case .freeze: return timeline.canFreeze
        case .join: return timeline.pictureIDs.count > 1
        case .cut, .copy: return timeline.drag == nil && timeline.canCopy
        case .paste: return timeline.drag == nil && timeline.canPaste
        case .duplicate: return timeline.drag == nil && timeline.duplicableGraphic != nil
        case .selectAll: return timeline.drag == nil && !project.content.map.entries.isEmpty
        case .extendSelection: return false
        case .zoomSelection: return !timeline.selection.isEmpty
        case .undo: return project.historyState.canUndo
        case .redo: return project.historyState.canRedo
        default: return true
        }
    }
}
