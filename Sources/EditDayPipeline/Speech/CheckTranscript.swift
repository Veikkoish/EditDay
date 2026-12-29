import EditDayCore
import EditDayMedia
import Foundation

extension Transcribe {
    /// Drops sentences made up in silence (`InventedSpeech`) and words crammed onto one instant (`PiledUpWords`), then listens
    /// again to gaps that hold sound (`MissedSpeech`), which often are where the crammed words belong.
    /// Best effort: the first transcript stands when this fails. No second look with OpenAI, where every request costs money.
    func checked(_ transcript: WordTranscript, audio: URL, engine: String, context: EngineContext,
                 hints: Vocabulary) async throws(PipelineError) -> WordTranscript {
        guard let silences = try? SilenceDetector.detect(wav: audio) else { return transcript }
        var transcript = transcript
        let duration = MediaProbe.audioDuration(audio) ?? .greatestFiniteMagnitude
        transcript.words = PiledUpWords.removing(from: InventedSpeech.removing(from: transcript.words, silences: silences, duration: duration))
        guard engine != "openai" else { return transcript }
        let gaps = MissedSpeech.gaps(in: transcript.words, silences: silences)
        guard !gaps.isEmpty else { return transcript }
        var context = context
        context.progress = nil
        // A second or two is too little to tell a language by.
        if context.language.isAuto { context.language = transcript.spoken }
        let speech = try engineFactory(engine, context)
        let slice = FileManager.default.temporaryDirectory.appendingPathComponent("editday-gap-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: slice) }
        var out = transcript
        for gap in gaps {
            guard !Task.isCancelled else { return transcript }
            guard (try? AudioExtractor.slice(gap, of: audio, to: slice)) != nil,
                  let heard = try? await speech.transcribe(audio: slice, hints: hints) else { continue }
            let words = heard.words.map { word in
                var word = word
                word.start += gap.lowerBound
                word.end += gap.lowerBound
                return word
            }
            out.words = MissedSpeech.adding(words, in: gap, to: out.words) ?? out.words
        }
        out.words = PiledUpWords.removing(from: out.words)
        return out
    }
}
