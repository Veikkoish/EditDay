import AppKit
import EditDayCore
import Foundation
import Observation

/// Writes what the user points at (`EditorUIState`) for `eday here`, shortly after it changes.
@MainActor
final class UIStatePublisher {
    private weak var app: AppModel?
    private let paths: EditDayPaths
    private var last: EditorUIState?
    private var quitting: NSObjectProtocol?

    init(app: AppModel, paths: EditDayPaths) {
        self.app = app
        self.paths = paths
        quitting = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            EditorUIState.clear(paths: paths)
        }
    }

    /// Writes the current state if it is new, then waits for the next change. Changes within the pause are one write.
    func publish() {
        guard app != nil else { return }
        let state = withObservationTracking { current() } onChange: { [weak self] in
            Task { @MainActor in
                let playing = self?.last?.playing == true
                try? await Task.sleep(for: .milliseconds(playing ? 250 : 80))
                self?.publish()
            }
        }
        guard state != last else { return }
        last = state
        if let state { try? state.save(paths: paths) } else { EditorUIState.clear(paths: paths) }
    }

    private func current() -> EditorUIState? {
        app?.project?.uiState
    }
}

extension ProjectModel {
    /// What the user points at right now.
    var uiState: EditorUIState {
        let selection = timeline.selection
        let primary = selection.primary.map { EditorUIState.Item($0) }
        let others = selection.targets.map { EditorUIState.Item($0) }.filter { $0 != primary }.sorted { $0.id < $1.id }
        return EditorUIState(project: directory.path, time: playback.time, playing: playback.isPlaying,
                             selected: [primary].compactMap { $0 } + others, mark: timeline.openMark, words: self.selection,
                             grading: panels.isOpen(.colors) ? color.targets.map(\.id) : nil)
    }
}
