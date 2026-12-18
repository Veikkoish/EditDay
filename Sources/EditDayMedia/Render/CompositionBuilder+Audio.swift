import AVFoundation
import EditDayCore

extension CompositionBuilder {
    struct AdditionalAudio {
        var tracks: [AVAssetTrack] = []
        var levels: [CMPersistentTrackID: Float] = [:]
        var channels = 1
    }

    static func addAudio(_ audio: ProjectAudio?, directory: URL?, composition: AVMutableComposition,
                         segments: [RenderTimeline.Segment], duration: CMTime) async throws(RenderError) -> AdditionalAudio {
        var result = AdditionalAudio()
        for clip in audio?.tracks ?? [] {
            guard let root = directory?.resolvingSymlinksInPath(), clip.offset.isFinite else {
                throw .invalidTimeline("Invalid audio clip: " + clip.name)
            }
            let url = root.appending(path: clip.asset).standardizedFileURL.resolvingSymlinksInPath()
            guard url.path.hasPrefix(root.standardizedFileURL.path + "/") else {
                throw .invalidTimeline("Audio asset outside project: " + clip.name)
            }
            let asset = AVURLAsset(url: url)
            do {
                guard let source = try await asset.loadTracks(withMediaType: .audio).first,
                      let dst = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
                else { throw RenderError.invalidTimeline("Missing audio for " + clip.name) }
                let range = try await source.load(.timeRange)
                if let format = try await source.load(.formatDescriptions).first,
                   let info = CMAudioFormatDescriptionGetStreamBasicDescription(format) {
                    result.channels = max(result.channels, Int(info.pointee.mChannelsPerFrame))
                }
                func place(start: Double, end: Double, output: Double) throws {
                    let first = time(max(range.start.seconds, start - clip.offset))
                    let last = time(min(range.end.seconds, end - clip.offset))
                    guard first < last else { return }
                    let at = time(output + first.seconds + clip.offset - start)
                    try dst.insertTimeRange(CMTimeRange(start: first, end: last), of: source, at: at)
                }
                if let id = clip.referenceSource {
                    for segment in segments where segment.sourceId == id {
                        try place(start: segment.sourceIn, end: segment.sourceOut, output: segment.outputStart)
                    }
                } else {
                    try place(start: 0, end: duration.seconds, output: 0)
                }
                result.tracks.append(dst)
                result.levels[dst.trackID] = clip.level.volume
            } catch {
                throw .reader("Cannot place audio " + clip.name + ": " + error.localizedDescription)
            }
        }
        return result
    }
}
