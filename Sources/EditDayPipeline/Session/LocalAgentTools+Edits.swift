import EditDayCore
import Foundation

extension LocalAgentTools {
    func edit(_ name: String, arguments a: [String: JSONValue], session: ProjectSession,
              snapshot: ProjectSnapshot, content: SessionContent) async throws(PipelineError) -> String {
        guard let version = a["version"]?.intValue else { throw .user("Missing version from status") }
        let base = EditBase(version: version, digest: try string(a, "digest"))
        guard EditBase(snapshot) == base else { throw ProjectSession.staleEdit }
        let updated: ProjectSnapshot
        switch name {
        case "cut_words", "restore_words":
            guard let first = a["first"]?.intValue, let last = a["last"]?.intValue, first >= 0, last >= first else {
                throw .user("Invalid inclusive word range")
            }
            let digest = try string(a, "wordsDigest")
            if name == "cut_words" { updated = try await session.removeWords(first...last, wordsDigest: digest, expected: base) }
            else { updated = try await session.restoreWords(first...last, wordsDigest: digest, expected: base) }
        case "add_cutaway":
            let lane = a["lane"]?.intValue ?? 0
            guard (-Cutaway.maxVideoTracks...1).contains(lane) else { throw .user("Invalid video/graphics lane") }
            updated = try await session.addCutaway(file: localFile(a), at: number(a, "time"), lane: lane, expected: base)
        case "remove_cutaway": updated = try await session.removeCutaway(id: string(a, "id"), expected: base)
        case "overlay_fades":
            guard let value = a["fades"] else { throw .user("Missing fades") }
            let fades: ClipFades
            do { fades = try JSONDecoder().decode(ClipFades.self, from: JSONEncoder().encode(value)) }
            catch { throw .user("Invalid fade settings") }
            updated = try await session.setOverlayFades(id: string(a, "id"), fades: fades, expected: base)
        case "overlay_transform":
            guard let value = a["transform"] else { throw .user("Missing transform") }
            let transform: OverlayTransform
            do { transform = try JSONDecoder().decode(OverlayTransform.self, from: JSONEncoder().encode(value)) }
            catch { throw .user("Invalid overlay transform") }
            updated = try await session.setOverlayTransform(id: string(a, "id"), transform: transform, expected: base)
        case "overlay_keyframes":
            guard let value = a["keys"] else { throw .user("Missing keys") }
            let keys: [OverlayKeyframe]
            do { keys = try JSONDecoder().decode([OverlayKeyframe].self, from: JSONEncoder().encode(value)) }
            catch { throw .user("Invalid overlay keyframes") }
            updated = try await session.setOverlayKeyframes(id: string(a, "id"), keys: keys, expected: base)
        case "video_audio":
            updated = try await session.setVideoAudio(id: string(a, "id"), enabled: a["enabled"]?.boolValue == true, expected: base)
        case "text_card":
            let name = a["preset"]?.stringValue ?? "Title"
            guard let preset = TextCardPreset.all.first(where: { $0.name == name }) else { throw .user("Unknown text preset") }
            updated = try await session.addTextCard(preset, text: string(a, "text"), at: number(a, "time"), expected: base).snapshot
        case "import_audio":
            updated = try await session.importAudio(file: localFile(a), referenceSource: a["referenceSource"]?.stringValue, expected: base)
        case "audio_mix":
            guard let value = a["mix"] else { throw .user("Missing audio mix") }
            let mix: ProjectAudio
            do { mix = try JSONDecoder().decode(ProjectAudio.self, from: JSONEncoder().encode(value)) }
            catch { throw .user("Invalid audio mix: " + error.localizedDescription) }
            updated = try await session.setAudioMix(mix, expected: base)
        case "accept_suggestion":
            updated = try await session.acceptSuggestion(id: string(a, "id"), expected: base, wordsDigest: string(a, "wordsDigest"))
        case "undo":
            updated = try HistoryService(projectDir: projectDir).undo(expectedVersion: base.version, expectedDigest: base.digest)
        default: throw .user("Unknown editing tool")
        }
        return try encoded(JSONValue.object(["version": .int(Int64(updated.version)), "digest": .string(updated.digest)]))
    }

    private func localFile(_ a: [String: JSONValue]) throws(PipelineError) -> URL {
        let path = try string(a, "file")
        guard path.hasPrefix("/") else { throw .user("Use an absolute local file path") }
        return URL(fileURLWithPath: path)
    }
}
