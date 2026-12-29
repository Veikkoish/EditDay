import AVFoundation
import EditDayCore

extension CompositionBuilder {
    struct AdditionalAudio {
        var tracks: [AVAssetTrack] = []
        var levels: [CMPersistentTrackID: Float] = [:]
        var channels = 1
        var ramps: [CMPersistentTrackID: [AudioRamp]] = [:]
        /// Tracks that follow the cuts of their camera clip.
        var linked: Set<CMPersistentTrackID> = []
        /// Where a track that begins or ends in the middle of its recording plays.
        var trimmed: [CMPersistentTrackID: CMTimeRange] = [:]
    }

    struct AudioRamp: Equatable {
        var range: CMTimeRange
        /// Relative to the track's static level, before mastering.
        var start: Float
        var end: Float
    }

    /// Maps the original asset's fade envelope onto this placed portion of the clip, which plays at `speed`.
    static func fadeRamps(_ fades: ClipFades?, asset: CMTimeRange, sourceStart: CMTime, sourceEnd: CMTime,
                          outputStart: CMTime, speed: Double = 1) -> [AudioRamp] {
        ramps(TrackEnvelope(start: asset.start.seconds, length: asset.duration.seconds, fades: fades),
              sourceStart: sourceStart, sourceEnd: sourceEnd, outputStart: outputStart, speed: speed)
    }

    /// Everything that changes the volume of this placed portion, as straight ramps one after the other.
    static func ramps(_ envelope: TrackEnvelope, sourceStart: CMTime, sourceEnd: CMTime, outputStart: CMTime, speed: Double) -> [AudioRamp] {
        let first = sourceStart.seconds
        return envelope.steps(from: first, to: sourceEnd.seconds, output: outputStart.seconds, speed: speed).compactMap { step in
            let start = outputStart + time((step.from - first) / speed), end = outputStart + time((step.to - first) / speed)
            guard end > start else { return nil }
            return AudioRamp(range: CMTimeRange(start: start, end: end), start: Float(step.start), end: Float(step.end))
        }
    }

    /// In order and never over each other, which AVFoundation answers with an exception. Each portion of a track rounds its own
    /// times, so the end of one can be a tick past the start of the next.
    static func separated(_ ramps: [AudioRamp]) -> [AudioRamp] {
        var out: [AudioRamp] = []
        for ramp in ramps.sorted(by: { $0.range.start < $1.range.start }) {
            guard let end = out.last?.range.end, ramp.range.start < end else { out.append(ramp); continue }
            guard ramp.range.end > end else { continue }
            out.append(AudioRamp(range: CMTimeRange(start: end, end: ramp.range.end), start: ramp.start, end: ramp.end))
        }
        return out
    }

    static func addAudio(_ audio: ProjectAudio?, directory: URL?, composition: AVMutableComposition,
                         timeline: RenderTimeline, duration: CMTime, voice: [UUID: URL] = [:]) async throws(RenderError) -> AdditionalAudio {
        var result = AdditionalAudio()
        for clip in audio?.tracks ?? [] {
            guard let root = directory?.resolvingSymlinksInPath(), clip.offset.isFinite else {
                throw .invalidTimeline("Invalid audio clip: " + clip.name)
            }
            let url = root.appending(path: clip.asset).standardizedFileURL.resolvingSymlinksInPath()
            guard url.path.hasPrefix(root.standardizedFileURL.path + "/") else {
                throw .invalidTimeline("Audio asset outside project: " + clip.name)
            }
            // AVFoundation only says that "the operation could not be completed".
            guard FileManager.default.fileExists(atPath: url.path) else {
                if clip.level.muted { continue }
                throw .unreadableSource(path: clip.asset, message: "the sound file is missing. Put it back or remove its track")
            }
            let asset = AVURLAsset(url: url)
            do {
                guard let source = try await asset.loadTracks(withMediaType: .audio).first,
                      let dst = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
                else { throw RenderError.invalidTimeline("Missing audio for " + clip.name) }
                let range = try await source.load(.timeRange)
                // Enhanced, second for second; how long it is, its trim and its fades stay those of the recording.
                let heard = voice[clip.id].map { AVURLAsset(url: $0) } ?? asset
                let sound = heard === asset ? source : try await heard.loadTracks(withMediaType: .audio).first ?? source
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
                let shape = TrackEnvelope(start: envelope.start.seconds, length: envelope.duration.seconds, fades: clip.fades,
                                          volume: clip.volumeKeyframes, duck: TrackEnvelope.duck(clip, timeline: timeline))
                func place(start: Double, end: Double, output: Double, speed: Double = 1) throws {
                    let first = time(max(usableStart, start - clip.offset))
                    let last = time(min(usableEnd, end - clip.offset))
                    guard first < last else { return }
                    let at = time(output + (first.seconds + clip.offset - start) / speed)
                    try dst.insertTimeRange(CMTimeRange(start: first, end: last), of: sound, at: at)
                    if speed != 1 {
                        // Both ends are rounded from the timeline, so back-to-back clips still meet exactly.
                        let until = time(output + (last.seconds + clip.offset - start) / speed)
                        dst.scaleTimeRange(CMTimeRange(start: at, duration: last - first), toDuration: max(until - at, time(0.001)))
                    }
                    ramps += Self.ramps(shape, sourceStart: first, sourceEnd: last, outputStart: at, speed: speed)
                }
                if let id = clip.referenceSource {
                    for segment in rampsJoined(timeline.segments) where segment.sourceId == id && segment.freeze == nil {
                        let pace = segment.pace
                        if pace.ramp != nil {
                            let first = max(segment.sourceIn, usableStart + clip.offset), last = min(segment.sourceOut, usableEnd + clip.offset)
                            guard last - first > 0.001 else { continue }
                            let at = time(segment.outputStart + pace.length(from: segment.sourceIn, to: first))
                            let until = time(segment.outputStart + pace.length(from: segment.sourceIn, to: last))
                            let changing = try await RampSound.file(of: heard, pace: pace, from: first, to: last, offset: clip.offset)
                            guard until > at, let track = try await changing.loadTracks(withMediaType: .audio).first else { continue }
                            try dst.insertTimeRange(CMTimeRange(start: .zero, duration: until - at), of: track, at: at)
                            ramps += Self.ramps(shape, pace: pace, from: first, to: last, offset: clip.offset, outputStart: at)
                            continue
                        }
                        try place(start: segment.sourceIn, end: segment.sourceOut, output: segment.outputStart,
                                  speed: segment.speed)
                    }
                } else {
                    try place(start: 0, end: duration.seconds, output: 0)
                }
                result.tracks.append(dst)
                result.levels[dst.trackID] = clip.level.volume
                if clip.referenceSource == nil, usableStart > range.start.seconds || usableEnd < range.end.seconds {
                    result.trimmed[dst.trackID] = try await dst.load(.segments).filter { !$0.isEmpty }.last?.timeMapping.target
                }
                if clip.referenceSource != nil { result.linked.insert(dst.trackID) }
                if !ramps.isEmpty { result.ramps[dst.trackID] = separated(ramps) }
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
            var played: CMTimeRange?
            for mapping in mappings {
                let start = max(mapping.source.start, available.start)
                let end = min(mapping.source.end, available.end)
                guard end > start else { continue }
                let at = mapping.target.start + start - mapping.source.start
                try destination.insertTimeRange(CMTimeRange(start: start, end: end), of: source, at: at)
                let piece = CMTimeRange(start: at, duration: end - start)
                played = played?.union(piece) ?? piece
            }
            guard let played else {
                composition.removeTrack(destination)
                return AdditionalAudio()
            }
            var channels = 1
            if let format = try await source.load(.formatDescriptions).first,
               let info = CMAudioFormatDescriptionGetStreamBasicDescription(format) {
                channels = Int(info.pointee.mChannelsPerFrame)
            }
            return AdditionalAudio(tracks: [destination], channels: channels, trimmed: [destination.trackID: played])
        } catch {
            composition.removeTrack(destination)
            throw error
        }
    }

}
