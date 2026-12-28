import EditDayCore
import EditDayPipeline
import Foundation
import Synchronization

/// What the "Extract One Sound…" sheet works on.
struct AudioExtractRequest: Identifiable {
    let id = UUID()
    let source: AudioExtractionSource
    let title: String
    let file: URL
    /// The clip's part of the file, in file seconds; nil for a whole file.
    let part: ClosedRange<Double>?
    /// Where a whole file's sound goes: the playhead. A clip's sound stays under its picture, so this is nil.
    var at: Double?
}

extension TimelineModel {
    /// V1 clips with sound and video overlays; nil for anything else.
    func extractRequest(for target: PrecisionTarget) -> AudioExtractRequest? {
        guard let project else { return nil }
        let content = project.content
        switch target {
        case .picture(let id):
            guard let entry = content.map.entries.first(where: { $0.cutID == id }),
                  let source = content.inputs.project.sources.first(where: { $0.id == entry.sourceId }),
                  source.hasAudio != false, !entry.isFrozen, entry.sourceIn < entry.sourceOut else { return nil }
            let file = content.inputs.sources[source.id] ?? mediaURL(source.path, in: project.directory)
            return AudioExtractRequest(source: .clip(target), title: file.lastPathComponent, file: file,
                part: entry.sourceIn...entry.sourceOut)
        case .graphic(let id):
            guard let clip = content.editing.cutaways.first(where: { $0.id == id }), clip.kind == "video",
                  clip.outputStart < clip.outputEnd else { return nil }
            let file = mediaURL(clip.asset, in: project.directory), start = clip.assetIn + clip.mediaOffset
            return AudioExtractRequest(source: .clip(target), title: file.lastPathComponent, file: file,
                part: start...(start + clip.duration))
        case .caption, .audio: return nil
        }
    }

    /// `path` is a media file of the project; its sound goes to the playhead.
    func extractRequest(media path: String) -> AudioExtractRequest? {
        guard let project else { return nil }
        let file = mediaURL(path, in: project.directory)
        return AudioExtractRequest(source: .media(path), title: file.lastPathComponent, file: file, part: nil,
                                   at: frames.seconds(frames.frame(at: project.playback.time)))
    }

    private func mediaURL(_ path: String, in directory: URL) -> URL {
        path.hasPrefix("/") ? URL(fileURLWithPath: path) : directory.appending(path: path)
    }

    /// One click: the clip's whole sound under the clip, or the whole file's at the playhead.
    func extractAudio(_ request: AudioExtractRequest) {
        extractAudio(from: request.source, options: AudioExtractionOptions(at: request.at))
    }

    /// Puts the sound on a new audio track and selects it. The media is made first, so this shows as work.
    func extractAudio(from source: AudioExtractionSource, options: AudioExtractionOptions, title: String = "Extracting audio",
                      done: String = "Audio is on its own track.") {
        guard let project, !extractingAudio else { return }
        if case .clip(let target) = source, isLocked(target) {
            project.statusLine = "Unlock the track before editing its clips."
            return
        }
        extractingAudio = true
        project.playback.pause()
        project.statusLine = nil
        let base = project.base
        let job = project.work.begin(title)
        let made = Mutex<UUID?>(nil)
        Task {
            let ok = await project.commit { session throws(PipelineError) in
                let result = try await session.extractAudio(from: source, options: options, expected: base)
                made.withLock { $0 = result.trackID }
                return result.snapshot
            }
            extractingAudio = false
            project.work.end(job)
            guard ok, let id = made.withLock({ $0 }) else { return }
            select(.audio(id))
            let muted = project.content.inputs.project.audioMix?.tracks.first { $0.id == id }?.level.muted == true
            project.statusLine = muted ? "The camera sound is on its own track, muted like the camera. Unmute it to hear it." : done + " ⌘Z undoes it."
        }
    }
}
