import Foundation

/// What quitting now would lose. Only things that cannot be picked up again: other work just starts over when it is needed.
public struct QuitWarning: Equatable, Sendable {
    public var title: String
    public var message: String

    /// nil: nothing is lost.
    @MainActor
    public static func make(voice: VoiceRecording?, exporting: Bool, uploading: Bool) -> QuitWarning? {
        if let voice, voice.hasUnsavedTake {
            return QuitWarning(title: "Quit and lose the voice-over?",
                               message: "The take is not in the project yet. To keep it, go back and press Done.")
        }
        if uploading {
            return QuitWarning(title: "Quit during an upload?", message: "The upload is not finished. Quitting stops it, and the video may not appear.")
        }
        guard exporting else { return nil }
        return QuitWarning(title: "Quit during an export?", message: "The video is not finished. Quitting stops it, and you would have to export again.")
    }
}
