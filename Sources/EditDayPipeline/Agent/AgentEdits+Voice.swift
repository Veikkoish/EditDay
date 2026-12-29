import EditDayCore
import Foundation

extension AgentEdits {
    /// Every voice clearer and more even. `percent` nil: as it is, or the standard amount when it was off. `off` wins.
    public func enhanceVoice(percent: Double? = nil, off: Bool = false) async throws(PipelineError) -> AgentEditResult {
        if let percent, !percent.isFinite || !(1...100).contains(percent) { throw .user("--amount must be 1 to 100 percent") }
        let opened = try await open(), before = opened.project.audioMix?.enhancement
        let amount = off ? nil : VoiceEnhance.stored(percent.map { $0 / 100 } ?? before ?? VoiceEnhance.standard)
        let line = amount.map { "voice enhanced \(VoiceEnhance.text($0))" } ?? "voice as recorded"
        guard amount != before else {
            return AgentEditResult(version: opened.base.version, id: nil, lines: [line, "it was like that already; nothing changed"])
        }
        var mix = opened.project.audioMix ?? ProjectAudio()
        mix.voiceEnhance = amount
        let saved = try await opened.session.setAudioMix(mix, expected: opened.base)
        var lines = ["\(line) (v\(saved.version))"]
        if amount != nil, VoiceCache.wanted(await opened.session.content.inputs).isEmpty { lines.append("note: no voice is heard in this video, so nothing changes") }
        return AgentEditResult(version: saved.version, id: nil, lines: lines)
    }
}
