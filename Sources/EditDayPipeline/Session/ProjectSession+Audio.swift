import EditDayCore
import EditDayMedia
import Foundation

extension ProjectSession {
    @discardableResult
    public func setVideoAudio(id: String, enabled: Bool, expected: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        try await edit(command: "video-audio", expected: expected) { project, _ throws(PipelineError) in
            let index = try Self.cutawayIndex(id, in: project)
            guard project.cutaways[index].kind == .video, project.cutaways[index].lane < 0 else {
                throw .user("Source audio is available for video tracks V2 and above.")
            }
            project.cutaways[index].includeAudio = enabled
            return "Video \(id): audio \(enabled ? "on" : "off")"
        }
    }

    /// Deletes an overlay track with its clips; see `OverlayTracks.delete`. Command `delete-track`.
    @discardableResult
    public func deleteTrack(lane: Int, expected: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        try await edit(command: "delete-track", expected: expected) { project, _ throws(PipelineError) in
            let count = project.cutaways.filter { $0.lane == lane }.count
            OverlayTracks.delete(lane: lane, project: &project)
            return "deleted track \(lane >= 0 ? "G\(lane + 1)" : "V\(1 - lane)") with \(count) clip\(count == 1 ? "" : "s")"
        }
    }

    @discardableResult
    public func setAudioMix(_ mix: ProjectAudio, expected: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        try await edit(command: "audio-mix", expected: expected) { project, _ throws(PipelineError) in
            project.audioMix = try Self.checked(mix)
            return "Updated audio mix"
        }
    }

    @discardableResult
    public func importAudio(file: URL, referenceSource: String?, expected: EditBase,
                            licensedPlatforms: [String]? = nil, attribution: String? = nil,
                            name: String? = nil, startOffset: Double? = nil, voice: Bool? = nil) async throws(PipelineError) -> ProjectSnapshot {
        let store = ProjectStore(directory: directory)
        let diskBase = try await io.run { () throws(PipelineError) -> EditBase in
            try wrapStore { () throws(StoreError) in EditBase(try store.loadSnapshot()) }
        }
        guard diskBase == expected, EditBase(snapshot) == expected else { throw Self.staleEdit }
        let id = UUID(), source = snapshot.project.sources.first { $0.id == referenceSource }
        let asset = "assets/audio/" + id.uuidString + "." + file.pathExtension
        let destination = directory.appending(path: asset)
        let reference = referenceSource.flatMap { content.inputs.sources[$0] }
        let offset: Double
        let info: MediaInfo
        do {
            info = try await MediaProbe.probe(file)
            guard info.hasAudio else { throw PipelineError.user("No audio track in " + file.lastPathComponent) }
            if referenceSource != nil {
                guard let reference else { throw PipelineError.user("Choose a clip with camera audio to align against.") }
                offset = try await AudioAlignment.offset(reference: reference, recording: file)
            } else { offset = max(0, startOffset ?? 0) }
            try await io.run { () throws(PipelineError) in
                do {
                    try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try FileManager.default.copyItem(at: file, to: destination)
                } catch { throw .user("Cannot copy audio: " + error.localizedDescription) }
            }
        } catch { throw .user("Cannot import " + file.lastPathComponent + ": " + error.localizedDescription) }
        var track = ProjectAudioTrack(id: id, name: name ?? file.lastPathComponent, asset: asset,
                                            referenceSource: referenceSource, offset: offset)
        if info.duration.isFinite, info.duration > 0 { track.sourceDuration = info.duration }
        track.licensedPlatforms = licensedPlatforms
        track.platforms = licensedPlatforms
        track.attribution = attribution
        track.voice = voice
        do {
            return try await add(track, alignedTo: source)
        } catch {
            // Other errors may follow a save.
            let nothingSaved = if case .store(.conflict) = error { true } else { error == Self.staleEdit }
            if nothingSaved {
                _ = try? await io.run { () throws(PipelineError) in
                    do { try FileManager.default.removeItem(at: destination) }
                    catch { throw .user(error.localizedDescription) }
                }
            }
            throw error
        }
    }

    /// Lining up long recordings takes a while. A new track only adds to the mix, so edits made meanwhile stay, except to
    /// the recording it was lined up with.
    func add(_ track: ProjectAudioTrack, alignedTo source: Source?) async throws(PipelineError) -> ProjectSnapshot {
        try await edit(command: "audio-mix") { project, _ throws(PipelineError) in
            guard project.sources.first(where: { $0.id == track.referenceSource }) == source else { throw Self.staleEdit }
            var mix = project.audioMix ?? ProjectAudio()
            mix.tracks.append(track)
            project.audioMix = try Self.checked(mix)
            return "Updated audio mix"
        }
    }

    private static func checked(_ mix: ProjectAudio) throws(PipelineError) -> ProjectAudio {
        guard ([-mix.camera.gainDB] + mix.tracks.map { -$0.level.gainDB }).allSatisfy({ (0...60).contains($0) }),
              mix.tracks.allSatisfy({ $0.offset.isFinite && $0.isTrimValid && ($0.fades?.isValid ?? true)
                  && ($0.duck?.isValid ?? true) && VolumeCurve.isValid($0.volumeKeyframes) }) else {
            throw .user("Invalid track level or offset.")
        }
        let range = ProjectAudio.loudnessRange
        guard mix.loudness.map(range.contains) ?? true else {
            throw .user("The loudness must be from \(Int(range.lowerBound)) to \(Int(range.upperBound)) LUFS.")
        }
        guard mix.voiceEnhance.map(VoiceEnhance.range.contains) ?? true else { throw .user("voiceEnhance must be from 0 to 1.") }
        return mix
    }
}
