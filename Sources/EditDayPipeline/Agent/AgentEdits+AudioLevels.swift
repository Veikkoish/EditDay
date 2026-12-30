import EditDayCore
import EditDayMedia
import Foundation

/// `seconds=dB` or `seconds=off` of `eday audio volume`, in timeline seconds.
public struct VolumePoint: Sendable, Equatable {
    public var time: Double
    /// Nil takes the point away.
    public var gainDB: Double?

    public init(_ text: String) throws(PipelineError) {
        let parts = text.split(separator: "=", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2, let time = Double(parts[0]), time.isFinite, time >= 0 else {
            throw .user("'\(text)' must look like seconds=dB, for example 4.5=-18, or 4.5=off")
        }
        self.time = time
        guard parts[1] != "off" else { return }
        guard let gain = Double(parts[1]), (VolumeCurve.bottom...0).contains(gain) else { throw .user("'\(text)': the volume is −60 to 0 dB") }
        gainDB = gain
    }
}

extension AgentEdits {
    /// Music goes down under speech by `decibels`; nil = no longer. Empty `ids`: every sound that is not a voice or a sound effect.
    public func duck(_ ids: [String], by decibels: Double?) async throws(PipelineError) -> AgentEditResult {
        if let decibels, !AudioDuck(by: decibels).isValid { throw .user("--by must be 1 to 40 dB") }
        let opened = try await open()
        guard var mix = opened.project.audioMix, !mix.tracks.isEmpty else { throw .user("there are no audio tracks; add music with eday audio add") }
        let chosen = ids.isEmpty ? mix.tracks.indices.filter { !mix.tracks[$0].isVoice && mix.tracks[$0].effect == nil } : try ids.map { id throws(PipelineError) in try Self.track(id, in: mix) }
        guard !chosen.isEmpty else { throw .user("every audio track is a voice or a sound effect (eday audio voice <id> off if one is music)") }
        for i in chosen {
            if decibels != nil, mix.tracks[i].isVoice {
                throw .user("\"\(mix.tracks[i].name)\" counts as a voice, and voices do not go down (if it is music: eday audio voice \(mix.tracks[i].id.uuidString) off)")
            }
            mix.tracks[i].duck = decibels.map { by in
                var duck = mix.tracks[i].duck ?? AudioDuck()
                duck.by = by
                return duck
            }
        }
        let names = chosen.map { "\"\(TimelineItem.short(mix.tracks[$0].name))\"" }.joined(separator: ", ")
        return try await save(mix, opened, id: chosen.count == 1 ? mix.tracks[chosen[0]].id.uuidString : nil,
                              line: decibels.map { "\(names) \(chosen.count == 1 ? "goes" : "go") down \(Format.number($0)) dB under speech" } ?? "\(names): no ducking")
    }

    public func setVoice(_ id: String, _ voice: Bool) async throws(PipelineError) -> AgentEditResult {
        let opened = try await open()
        guard var mix = opened.project.audioMix else { throw .user("there are no audio tracks") }
        let i = try Self.track(id, in: mix)
        mix.tracks[i].voice = voice
        return try await save(mix, opened, id: mix.tracks[i].id.uuidString, line: "\"\(TimelineItem.short(mix.tracks[i].name))\" \(voice ? "is a voice" : "is not a voice")")
    }

    /// Adds, changes and takes away volume points; `clear` starts from none.
    public func setVolume(_ id: String, _ points: [VolumePoint], clear: Bool = false) async throws(PipelineError) -> AgentEditResult {
        let opened = try await open(), map = opened.content.map
        guard var mix = opened.project.audioMix else { throw .user("there are no audio tracks") }
        let i = try Self.track(id, in: mix), known = opened.content.playable(mix.tracks[i])
        var curve = VolumeCurve(clear ? nil : mix.tracks[i].volumeKeyframes)
        for point in points {
            guard let at = known.recordingTime(atOutput: point.time, map: map) else {
                throw .user("\"\(TimelineItem.short(known.name))\" does not play at \(Format.number(point.time)) s")
            }
            if let gain = point.gainDB { curve = curve.setting(gain, at: at) } else if let less = curve.removing(near: at, reach: 0.05) { curve = less } else {
                throw .user("there is no volume point at \(Format.number(point.time)) s")
            }
        }
        mix.tracks[i].volumeKeyframes = curve.stored
        let text = opened.content.volumeText(mix.tracks[i])
        return try await save(mix, opened, id: mix.tracks[i].id.uuidString,
                              line: text.map { "volume of \"\(TimelineItem.short(known.name))\": \($0)" } ?? "\"\(TimelineItem.short(known.name))\" has no volume points")
    }

    private func save(_ mix: ProjectAudio, _ opened: Opened, id: String?, line: String) async throws(PipelineError) -> AgentEditResult {
        guard mix != opened.project.audioMix else {
            return AgentEditResult(version: opened.base.version, id: id, lines: [line, "it was like that already; nothing changed"])
        }
        let saved = try await opened.session.setAudioMix(mix, expected: opened.base)
        var lines = ["\(line) (v\(saved.version))"]
        if let note = await opened.session.content.duckNote { lines.append("note: " + note) }
        return AgentEditResult(version: saved.version, id: id, lines: lines)
    }

    private static func track(_ id: String, in mix: ProjectAudio) throws(PipelineError) -> Int {
        guard let i = mix.tracks.firstIndex(where: { $0.id.uuidString == id.uppercased() }) else {
            throw .user("no audio track \(id) (see eday timeline)")
        }
        return i
    }
}

extension SessionContent {
    /// What to know about the speech that sounds go down under; nil when none does or all is as expected.
    public var duckNote: String? { inputs.duckNote }

    /// The track with its length, which older projects do not store.
    func playable(_ track: ProjectAudioTrack) -> ProjectAudioTrack {
        guard track.sourceDuration == nil, let dir = inputs.projectDir else { return track }
        var known = track
        known.sourceDuration = MediaProbe.audioDuration(dir.appendingPathComponent(track.asset))
        return known
    }

    /// Volume points in timeline seconds: `2=-18 dB, 4.5=0 dB`. Points that do not play now are counted.
    func volumeText(_ track: ProjectAudioTrack) -> String? {
        let keys = VolumeCurve(track.volumeKeyframes).keys, known = playable(track)
        guard !keys.isEmpty else { return nil }
        let shown = keys.compactMap { key in known.outputTime(ofRecording: key.time, map: map).map { "\(Format.number($0))=\(Format.number(key.gainDB))" } }
        let more = shown.count > 12 ? " and \(shown.count - 12) more" : "", cut = keys.count - shown.count
        return shown.prefix(12).joined(separator: " ") + more + (cut > 0 ? "\(shown.isEmpty ? "" : ", ")\(cut) in a part that does not play" : "")
    }
}

extension RenderInputs {
    var duckNote: String? {
        guard project.audioMix?.tracks.contains(where: { $0.ducks && !$0.level.muted }) == true else { return nil }
        let files = Dictionary(project.sources.map { ($0.id, URL(fileURLWithPath: $0.path).lastPathComponent) }, uniquingKeysWith: { a, _ in a })
        return timeline.speech?.note { files[$0] ?? $0 }.map { "ducking: " + $0 }
    }

    /// The speech heard with another mix, for an export that leaves tracks out.
    func speech(in mix: ProjectAudio) -> HeardSpeech? {
        guard timeline.speech != nil else { return nil }
        return HeardSpeech.find(in: project, mix: Self.measured(mix, projectDir: projectDir), words: words, map: detailed.map)
    }

    /// Tracks of older projects do not say how long they are.
    static func measured(_ mix: ProjectAudio, projectDir: URL?) -> ProjectAudio {
        guard let projectDir else { return mix }
        var mix = mix
        for i in mix.tracks.indices where mix.tracks[i].sourceDuration == nil {
            mix.tracks[i].sourceDuration = MediaProbe.audioDuration(projectDir.appendingPathComponent(mix.tracks[i].asset))
        }
        return mix
    }
}
