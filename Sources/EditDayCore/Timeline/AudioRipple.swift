import Foundation

/// Keeps independent sound (voice-overs, extracted sound, later music) over its footage when an edit moves the footage,
/// as photos and graphics do. Sound that already plays when the edit happens runs on. Pure.
///
/// A sound effect belongs to the moment it marks, so it moves by where it lands, whatever plays before it.
/// Recordings linked to a camera clip follow its cuts by themselves and are left alone.
enum AudioRipple {
    private static let epsilon = 1e-6

    /// `moved` gives the new place of an output time. `restoring`: footage comes back, so music that starts the video,
    /// or carries on right after music that stays, stays too.
    /// `strict`: everything that starts later moves by the same amount, also into sound that runs on.
    static func move(_ project: inout Project, restoring: Bool = false, strict: Bool = false, _ moved: (Double) -> Double) {
        guard var mix = project.audioMix else { return }
        func start(_ track: ProjectAudioTrack) -> Double { track.offset + max(track.effect?.lands ?? 0, track.trimIn ?? 0) }
        let order = mix.tracks.indices
            .filter { mix.tracks[$0].referenceSource == nil && start(mix.tracks[$0]).isFinite }
            .sorted { start(mix.tracks[$0]) < start(mix.tracks[$1]) }
        var placed: [(oldEnd: Double, newEnd: Double, stays: Bool)] = []
        for i in order {
            let old = start(mix.tracks[i]), oldEnd = mix.tracks[i].outputEnd
            var new = moved(old)
            guard new.isFinite else { continue }
            if mix.tracks[i].effect != nil {
                mix.tracks[i].offset += new - old
                continue
            }
            if new < old, !strict {
                // Never into sound that was over before this began: two songs in a row stay in a row.
                let limit = placed.filter { $0.oldEnd <= old + epsilon }.map(\.newEnd).max() ?? -.infinity
                new = max(new, min(old, limit))
            } else if restoring, new > old, old <= epsilon || placed.contains(where: { $0.stays && abs($0.oldEnd - old) < epsilon }) {
                new = old
            }
            if new != old { mix.tracks[i].offset += new - old }
            if let oldEnd { placed.append((oldEnd, oldEnd + new - old, abs(new - old) < epsilon)) }
        }
        project.audioMix = mix
    }
}
