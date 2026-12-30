import CryptoKit
import EditDayCore
import EditDayMedia
import Foundation

/// One sound effect to put on the timeline.
public struct SoundEffectPlacement: Sendable, Equatable {
    public var file: URL
    /// `SoundEffectKind`, or another word.
    public var kind: String
    /// Timeline seconds where it lands.
    public var time: Double
    /// Nil = under the voice, as its kind wants.
    public var gainDB: Double?

    public init(file: URL, kind: String, time: Double, gainDB: Double? = nil) {
        self.file = file; self.kind = kind; self.time = time; self.gainDB = gainDB
    }
}

extension ProjectSession {
    /// Puts sound effects on the timeline as one undo step. Command `sound-effects`. The files are copied into the project; one
    /// that is used several times is there once.
    @discardableResult
    public func addSoundEffects(_ placements: [SoundEffectPlacement], expected: EditBase) async throws(PipelineError) -> (snapshot: ProjectSnapshot, ids: [UUID]) {
        guard !placements.isEmpty else { throw .user("no sound effects to add") }
        guard EditBase(snapshot) == expected else { throw Self.staleEdit }
        let content = content, length = content.duration
        guard placements.allSatisfy({ $0.time.isFinite && $0.time >= 0 && $0.time < length }) else {
            throw .user("a sound effect must be on the timeline (0–\(Format.number(length, 2)) s)")
        }
        guard placements.allSatisfy({ $0.gainDB.map((-60.0...0).contains) ?? true }) else { throw .user("the level is −60 to 0 dB") }
        var assets: [URL: (path: String, seconds: Double)] = [:], shapes: [String: EffectShape] = [:], tracks: [ProjectAudioTrack] = []
        for placement in placements {
            let kind = SoundEffectKind(rawValue: placement.kind), key = "\(kind?.isRun ?? false) \(placement.file.path)"
            if assets[placement.file] == nil {
                let info: MediaInfo
                do { info = try await MediaProbe.probe(placement.file) } catch { throw .media(error) }
                guard info.hasAudio else { throw .user("no sound in \(placement.file.lastPathComponent)") }
                assets[placement.file] = (try await keepEffect(placement.file), info.duration)
            }
            if shapes[key] == nil {
                do { shapes[key] = try await EffectMeter.measure(placement.file, run: kind?.isRun ?? false) } catch {
                    if case .noTracks = error { throw .user("nothing can be heard in \(placement.file.lastPathComponent)") }
                    throw .media(error)
                }
            }
            guard let asset = assets[placement.file], let shape = shapes[key] else { continue }
            let voice = placement.gainDB == nil ? await Self.voiceLevel(content, at: placement.time) : 0
            var track = Self.effectTrack(placement, kind: kind, shape: shape, asset: asset.path, voice: voice, length: length)
            track.sourceDuration = asset.seconds
            tracks.append(track)
        }
        let made = tracks
        let saved = try await edit(command: "sound-effects", expected: expected) { project, _ throws(PipelineError) in
            var mix = project.audioMix ?? ProjectAudio()
            mix.tracks += made
            project.audioMix = mix
            return made.count == 1 ? "Added a sound effect" : "Added \(made.count) sound effects"
        }
        return (saved, made.map(\.id))
    }

    /// The part of the file that is heard, so that it lands on its moment.
    static func effectTrack(_ placement: SoundEffectPlacement, kind: SoundEffectKind?, shape: EffectShape, asset: String,
                            voice: Double, length: Double) -> ProjectAudioTrack {
        let lands = kind?.landsOnPeak == true ? shape.peak : shape.start
        // What would play before the video begins is left out.
        let from = max(shape.start, lands - min(kind?.lead ?? 0, placement.time))
        // An effect never makes the video longer.
        let to = max(from + 0.02, min(shape.end, lands + min(kind?.tail ?? 3, length - placement.time)))
        var track = ProjectAudioTrack(id: UUID(), name: placement.file.deletingPathExtension().lastPathComponent, asset: asset,
                                      referenceSource: nil, offset: placement.time - lands)
        track.trimIn = from
        track.trimOut = to
        track.fades = ClipFades(fadeIn: from > shape.start ? 0.05 : 0, fadeOut: to < shape.end ? min(0.15, (to - from) / 3) : 0)
        track.effect = SoundEffect(kind: placement.kind, lands: lands)
        track.voice = false
        track.level.gainDB = placement.gainDB ?? min(0, max(-60, voice + (kind?.underVoice ?? -8) - shape.levelDB)).rounded()
        return track
    }

    /// How loud the voice is around a moment of the video, in dBFS; a usual level where that is not known.
    static func voiceLevel(_ content: SessionContent, at time: Double) async -> Double {
        let mix = content.inputs.project.audioMix ?? ProjectAudio(), usual = -20.0
        let near = content.map.entries.filter { !$0.isFrozen }.min { a, b in
            func away(_ e: TimelineMap.Entry) -> Double { max(e.outputStart - time, time - e.outputEnd, 0) }
            return away(a) < away(b)
        }
        guard let near else { return usual }
        let at = near.source(atOutput: min(near.outputEnd, max(near.outputStart, time)))
        var level: Double?
        if !mix.camera.muted, let file = content.inputs.sources[near.sourceId] {
            level = await EffectMeter.speechLevel(file, around: at).map { $0 + mix.camera.gainDB }
        } else if let mic = mix.tracks.first(where: { $0.referenceSource == near.sourceId && !$0.level.muted }), let dir = content.inputs.projectDir {
            level = await EffectMeter.speechLevel(dir.appendingPathComponent(mic.asset), around: at - mic.offset).map { $0 + mic.level.gainDB }
        }
        // Room noise is no voice, and nobody records louder than the upper end.
        return min(-10, max(-32, level ?? usual))
    }

    /// Named after what is in it, so the same sound is copied once.
    private func keepEffect(_ file: URL) async throws(PipelineError) -> String {
        let directory = directory
        return try await io.run { () throws(PipelineError) in
            do {
                let data = try Data(contentsOf: file, options: .mappedIfSafe)
                let hash = SHA256.hash(data: data).prefix(6).map { String(format: "%02x", $0) }.joined()
                let path = "assets/audio/sfx-\(hash).\(file.pathExtension.lowercased())", to = directory.appendingPathComponent(path)
                guard !FileManager.default.fileExists(atPath: to.path) else { return path }
                try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: to, options: .atomic)
                return path
            } catch { throw .user("cannot copy \(file.lastPathComponent): \(error.localizedDescription)") }
        }
    }
}
