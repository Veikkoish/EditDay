import Foundation

/// The camera sound level new projects start with. Saved apart from the caption look, so changing one keeps the other.
public enum CameraSoundDefault {
    /// The levels Settings offers, in dB. Projects themselves allow -60...0.
    public static let range = -30.0...0.0

    /// Sets the level on a project. Full volume leaves a project without its own mix untouched.
    public static func apply(_ gainDB: Double, to project: inout Project) {
        guard gainDB.isFinite else { return }
        let gain = min(0, max(-60, gainDB))
        guard gain != 0 || project.audioMix != nil else { return }
        var mix = project.audioMix ?? ProjectAudio()
        mix.camera.gainDB = gain
        project.audioMix = mix
    }
}
