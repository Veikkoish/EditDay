import EditDayCore
import Foundation

public struct SoundEffectPlan: Codable, Sendable, Equatable {
    public var version: Int
    public var cues: [SoundEffectCue]

    public var humanLines: [String] {
        guard !cues.isEmpty else { return ["nothing on the timeline asks for a sound effect"] }
        let lines = cues.prefix(25).map { "\(Format.number($0.time, 2)) s  \($0.kind.rawValue)  \($0.reason)" }
        return ["Nothing changed yet."] + lines + (cues.count > 25 ? ["and \(cues.count - 25) more"] : [])
            + ["add them all with --apply, some with --only whoosh,click, or one with eday sfx add <kind> --at <seconds>"]
    }
}

extension AgentEdits {
    /// `what`: a number of the last search, a kind, or words.
    public func addSoundEffect(_ what: String, at time: Double, as kind: String? = nil, gainDB: Double? = nil,
                               sounds: SoundEffects = SoundEffects()) async throws(PipelineError) -> AgentEditResult {
        try await perform { o throws(PipelineError) in
            let length = o.content.duration
            // Before anything is loaded from the web.
            guard time.isFinite, time >= 0, time < length else { throw .user("--at must be on the timeline (0–\(Format.number(length, 2)) s)") }
            let sound = try await sounds.resolve(what, as: kind, projectDir: projectDir)
            let made = try await o.session.addSoundEffects([SoundEffectPlacement(file: sound.file, kind: sound.kind, time: time, gainDB: gainDB)], expected: o.base)
            let id = made.ids.first?.uuidString
            let level = made.snapshot.project.audioMix?.tracks.last.map { ", \(Format.number($0.level.gainDB)) dB" } ?? ""
            return (made.snapshot, id, "\(sound.kind) \"\(TimelineItem.short(sound.file.deletingPathExtension().lastPathComponent))\" lands at \(Format.number(time, 2)) s\(level), track \(id ?? "")")
        }
    }

    /// Where sound effects could go. Changes nothing.
    public func soundEffectPlan(only kinds: Set<SoundEffectKind> = []) async throws(PipelineError) -> SoundEffectPlan {
        let o = try await open()
        return SoundEffectPlan(version: o.base.version, cues: Self.cues(o, kinds))
    }

    /// Puts the planned effects on the timeline, as one undo step. Each kind sounds the same everywhere.
    public func applySoundEffectPlan(only kinds: Set<SoundEffectKind> = [], sounds: SoundEffects = SoundEffects()) async throws(PipelineError) -> AgentEditResult {
        let o = try await open(), cues = Self.cues(o, kinds)
        guard !cues.isEmpty else { return AgentEditResult(version: o.base.version, id: nil, lines: ["nothing on the timeline asks for a sound effect; nothing changed"]) }
        var files: [SoundEffectKind: URL] = [:]
        for kind in Set(cues.map(\.kind)).sorted(by: { $0.rawValue < $1.rawValue }) { files[kind] = try await sounds.pick(kind) }
        let made = try await o.session.addSoundEffects(cues.compactMap { cue in
            files[cue.kind].map { SoundEffectPlacement(file: $0, kind: cue.kind.rawValue, time: cue.time) }
        }, expected: o.base)
        let lines = cues.prefix(25).map { "\(Format.number($0.time, 2)) s  \($0.kind.rawValue)  \($0.reason)" }
        let version = made.snapshot.version
        let summary = "added \(cues.count) sound effect\(cues.count == 1 ? "" : "s") (v\(version)); eday undo takes them all away"
        return AgentEditResult(version: version, id: nil, lines: [summary] + lines)
    }

    private static func cues(_ o: Opened, _ kinds: Set<SoundEffectKind>) -> [SoundEffectCue] {
        SoundEffectCues.find(in: o.project, timeline: o.content.timeline, map: o.content.map).filter { kinds.isEmpty || kinds.contains($0.kind) }
    }
}
