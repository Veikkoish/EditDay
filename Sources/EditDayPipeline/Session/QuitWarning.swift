import EditDayCore
import Foundation

/// What quitting now would lose or stop.
public struct QuitWarning: Equatable, Sendable {
    public var title: String
    public var message: String

    /// nil: nothing is lost. `working`: names of whatever else is running, as in the top bar.
    @MainActor
    public static func make(voice: VoiceRecording?, exporting: Bool, uploading: Bool, working: [String] = []) -> QuitWarning? {
        if let voice, voice.hasUnsavedTake {
            return QuitWarning(title: "Quit and lose the voice-over?",
                               message: "The take is not in the project yet. To keep it, go back and press Done.")
        }
        if uploading {
            return QuitWarning(title: "Quit during an upload?", message: "The upload is not finished. Quitting stops it, and the video may not appear.")
        }
        if exporting {
            return QuitWarning(title: "Quit during an export?", message: "The video is not finished. Quitting stops it, and you would have to export again.")
        }
        guard let first = working.first else { return nil }
        let more = working.count - 1
        return QuitWarning(title: "Quit while EditDay is working?",
                           message: "“\(first)”\(more == 0 ? " is" : " and \(counted(more, "other task")) are") not finished. "
                               + "Quitting stops \(more == 0 ? "it" : "them").")
    }
}
