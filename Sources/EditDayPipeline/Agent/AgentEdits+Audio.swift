import EditDayCore
import Foundation

extension AgentEdits {
    public func importAudio(_ file: URL, reference: String?, at time: Double?) async throws(PipelineError) -> AgentEditResult {
        try await perform { o throws(PipelineError) in
            if let time {
                let end = o.content.duration
                guard time.isFinite, time >= 0, end <= 0 || time < end else {
                    throw .user("--at must be on the timeline (0–\(Format.number(end, 2)) s); the sound would not be heard")
                }
            }
            let saved = try await o.session.importAudio(file: file, referenceSource: reference, expected: o.base, startOffset: time)
            let id = saved.project.audioMix?.tracks.last?.id.uuidString
            return (saved, id, "added audio \(file.lastPathComponent) as \(id ?? "a track")")
        }
    }

    public func mix() async throws(PipelineError) -> ProjectAudio { try await open().project.audioMix ?? ProjectAudio() }

    public func setMix(_ value: JSONValue) async throws(PipelineError) -> AgentEditResult {
        let mix: ProjectAudio
        do { mix = try JSONDecoder().decode(ProjectAudio.self, from: JSONEncoder().encode(value)) }
        catch { throw .user("Invalid audio mix: " + ReadableDecoding.message(error)) }
        return try await perform { o throws(PipelineError) in
            try Self.checkTracks(mix, before: o.project.audioMix, projectDir: projectDir)
            return (try await o.session.setAudioMix(mix, expected: o.base), nil, "updated the audio mix")
        }
    }

    /// A track whose sound is not in the project would stop every later render.
    private static func checkTracks(_ mix: ProjectAudio, before: ProjectAudio?, projectDir: URL) throws(PipelineError) {
        guard Set(mix.tracks.map(\.id)).count == mix.tracks.count else { throw .user("Invalid audio mix: two tracks have the same id") }
        let known = Set(before?.tracks.map(\.asset) ?? [])
        for track in mix.tracks where !known.contains(track.asset) {
            var folder: ObjCBool = false
            guard !track.asset.isEmpty, !RenderInputs.isOutside(asset: track.asset, projectDir: projectDir),
                  FileManager.default.fileExists(atPath: projectDir.appendingPathComponent(track.asset).path, isDirectory: &folder), !folder.boolValue
            else { throw .user("Invalid audio mix: no sound '\(track.asset)' in the project; add it with eday audio add") }
        }
    }

    public func findSounds(in source: String) async throws(PipelineError) -> [DetectedSound] {
        let o = try await open()
        return try await o.session.findSounds(in: Self.audioSource(source, project: o.project))
    }

    public func extractAudio(from source: String, options: AudioExtractionOptions) async throws(PipelineError) -> AgentEditResult {
        try await perform { o throws(PipelineError) in
            let made = try await o.session.extractAudio(from: Self.audioSource(source, project: o.project), options: options, expected: o.base)
            return (made.snapshot, made.trackID.uuidString, "sound of \(source) is now track \(made.trackID.uuidString)")
        }
    }

    /// An overlay id, `V1:<id>` for a clip on V1, an audio track id, or a project-relative file.
    static func audioSource(_ source: String, project: Project) throws(PipelineError) -> AudioExtractionSource {
        let cuts = TimelineBuilder.effectiveCuts(project)
        if source.hasPrefix("V1:"), let cut = cuts.first(where: { "V1:" + $0.id == source }) { return .clip(.picture(cut.id)) }
        if project.cutaways.contains(where: { $0.id == source }) { return .clip(.graphic(source)) }
        if let id = UUID(uuidString: source), project.audioMix?.tracks.contains(where: { $0.id == id }) == true { return .clip(.audio(id)) }
        if cuts.contains(where: { $0.id == source }) { return .clip(.picture(source)) }
        guard source.contains("/") || source.contains(".") else { throw .user("No clip, track or file named " + source) }
        return .media(source)
    }
}
