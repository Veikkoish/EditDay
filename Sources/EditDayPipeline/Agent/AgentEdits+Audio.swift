import EditDayCore
import Foundation

extension AgentEdits {
    public func importAudio(_ file: URL, reference: String?, at time: Double?) async throws(PipelineError) -> AgentEditResult {
        try await perform { o throws(PipelineError) in
            let saved = try await o.session.importAudio(file: file, referenceSource: reference, expected: o.base, startOffset: time)
            let id = saved.project.audioMix?.tracks.last?.id.uuidString
            return (saved, id, "added audio \(file.lastPathComponent) as \(id ?? "a track")")
        }
    }

    public func mix() async throws(PipelineError) -> ProjectAudio { try await open().project.audioMix ?? ProjectAudio() }

    public func setMix(_ value: JSONValue) async throws(PipelineError) -> AgentEditResult {
        let mix: ProjectAudio
        do { mix = try JSONDecoder().decode(ProjectAudio.self, from: JSONEncoder().encode(value)) }
        catch { throw .user("Invalid audio mix: " + error.localizedDescription) }
        return try await perform { o throws(PipelineError) in
            (try await o.session.setAudioMix(mix, expected: o.base), nil, "updated the audio mix")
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
