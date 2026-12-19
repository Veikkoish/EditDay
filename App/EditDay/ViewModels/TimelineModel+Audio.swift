import EditDayCore
import EditDayPipeline
import Foundation

extension TimelineModel {
    /// Apply a frame edit to one independent track using the duration loaded by its lane.
    func editAudio(_ id: UUID, change: (ProjectAudioTrack, Double, FrameGrid) throws -> [ProjectAudioTrack]) {
        guard let project, !committing, let duration = audioDurations[id],
              var mix = project.content.inputs.project.audioMix,
              let index = mix.tracks.firstIndex(where: { $0.id == id }) else { return }
        do {
            var replacement = try change(mix.tracks[index], duration, frames)
            for i in replacement.indices where replacement[i].sourceDuration == nil {
                replacement[i].sourceDuration = duration
            }
            mix.tracks.replaceSubrange(index...index, with: replacement)
        } catch {
            project.statusLine = "Audio edge is already at its limit."
            return
        }
        guard mix != project.content.inputs.project.audioMix else { return }
        let value = mix, base = project.base
        project.playback.pause()
        commit { session throws(PipelineError) in
            try await session.setAudioMix(value, expected: base)
        }
    }
}
