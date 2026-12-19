import AVFoundation
import EditDayCore

extension CompositionBuilder {
    struct AdditionalAudio {
        var tracks: [AVAssetTrack] = []
        var levels: [CMPersistentTrackID: Float] = [:]
        var channels = 1
        var ramps: [CMPersistentTrackID: [AudioRamp]] = [:]
    }

    struct AudioRamp {
        var range: CMTimeRange
        /// Relative to the track's static level, before mastering.
        var start: Float
        var end: Float
    }

    /// Maps the original asset's fade envelope onto this placed portion of the clip.
    static func fadeRamps(_ fades: ClipFades?, asset: CMTimeRange, sourceStart: CMTime, sourceEnd: CMTime,
                          outputStart: CMTime) -> [AudioRamp] {
        guard let fades, fades.isValid, fades.fadeIn > 0 || fades.fadeOut > 0 else { return [] }
        let duration = asset.duration.seconds
        guard duration.isFinite, duration > 0 else { return [] }
        let normalized = fades.normalized(duration: duration)
        let origin = asset.start.seconds
        let first = sourceStart.seconds, last = sourceEnd.seconds
        guard origin.isFinite, first.isFinite, last.isFinite, last > first else { return [] }
        let points = ([first, last, origin + normalized.fadeIn, origin + duration - normalized.fadeOut])
            .filter { $0 >= first && $0 <= last }.sorted()
        var ramps: [AudioRamp] = []
        for (a, b) in zip(points, points.dropFirst()) where b > a {
            let start = outputStart + time(a - first)
            let end = outputStart + time(b - first)
            guard end > start else { continue }
            ramps.append(AudioRamp(range: CMTimeRange(start: start, end: end),
                                  start: Float(normalized.gain(at: a - origin, duration: duration)),
                                  end: Float(normalized.gain(at: b - origin, duration: duration))))
        }
        return ramps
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
                var ramps: [AudioRamp] = []
                // Trim narrows the usable part of the recording; fades then follow the trimmed edges.
                let usableStart = max(range.start.seconds, clip.trimIn ?? 0)
                let usableEnd = min(range.end.seconds, clip.trimOut ?? .infinity)
                guard usableEnd > usableStart else { throw RenderError.invalidTimeline("Empty trim for " + clip.name) }
                let envelope = CMTimeRange(start: time(usableStart), end: time(usableEnd))
                func place(start: Double, end: Double, output: Double) throws {
                    let first = time(max(usableStart, start - clip.offset))
                    let last = time(min(usableEnd, end - clip.offset))
                    guard first < last else { return }
                    let at = time(output + first.seconds + clip.offset - start)
                    try dst.insertTimeRange(CMTimeRange(start: first, end: last), of: source, at: at)
                    ramps += fadeRamps(clip.fades, asset: envelope, sourceStart: first, sourceEnd: last, outputStart: at)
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
                if !ramps.isEmpty { result.ramps[dst.trackID] = ramps }
            } catch {
                throw .reader("Cannot place audio " + clip.name + ": " + error.localizedDescription)
            }
        }
        return result
    }
    /// Follows the exact video mappings so source trims, timeline offsets and loops stay in sync.
    /// A video without an audio stream is valid and simply contributes no sound.
    static func addVideoAudio(asset: AVURLAsset, video: AVMutableCompositionTrack,
                              composition: AVMutableComposition) async throws -> AdditionalAudio {
        guard let source = try await asset.loadTracks(withMediaType: .audio).first else { return AdditionalAudio() }
        let available = try await source.load(.timeRange)
        let mappings = try await video.load(.segments).filter { !$0.isEmpty }.map(\.timeMapping)
        guard let destination = composition.addMutableTrack(withMediaType: .audio,
                                                            preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw RenderError.invalidTimeline("Cannot add video clip audio") }
        do {
            var inserted = false
            for mapping in mappings {
                let start = max(mapping.source.start, available.start)
                let end = min(mapping.source.end, available.end)
                guard end > start else { continue }
                let at = mapping.target.start + start - mapping.source.start
                try destination.insertTimeRange(CMTimeRange(start: start, end: end), of: source, at: at)
                inserted = true
            }
            guard inserted else {
                composition.removeTrack(destination)
                return AdditionalAudio()
            }
            var channels = 1
            if let format = try await source.load(.formatDescriptions).first,
               let info = CMAudioFormatDescriptionGetStreamBasicDescription(format) {
                channels = Int(info.pointee.mChannelsPerFrame)
            }
            return AdditionalAudio(tracks: [destination], channels: channels)
        } catch {
            composition.removeTrack(destination)
            throw error
        }
    }

}
