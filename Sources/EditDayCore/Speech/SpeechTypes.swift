import Foundation

/// One recognized word with source-audio timing (seconds from the start of the extracted audio,
/// which equals source time for the source it was extracted from).
public struct Word: Codable, Sendable, Equatable {
    public var text: String
    public var start: Double
    public var end: Double
    /// 0…1 when the engine provides it.
    public var confidence: Double?
    /// Source the times belong to, for a transcript of an edited timeline. Nil = the transcript's `source`.
    public var source: String?

    public init(text: String, start: Double, end: Double, confidence: Double? = nil, source: String? = nil) {
        self.text = text; self.start = start; self.end = end; self.confidence = confidence; self.source = source
    }
}

/// Engine output, normalized. Stored as `derived/words.<engine>.json` (raw) and `derived/words.json` (corrected, current).
public struct WordTranscript: Codable, Sendable, Equatable {
    /// Engine id: `apple`, `whisper`, `openai`, `gold`, …
    public var engine: String
    /// Model or engine detail, e.g. `ggml-large-v3-turbo`.
    public var model: String?
    /// Source id in project.json this transcript belongs to.
    public var source: String?
    public var language: String?
    public var words: [Word]
    /// Made from a timeline that already leaves footage out, so gaps between words can hide speech. Nil = everything was heard.
    public var ofEditedTimeline: Bool?

    public init(engine: String, model: String? = nil, source: String? = nil, language: String? = nil, words: [Word]) {
        self.engine = engine; self.model = model; self.source = source; self.language = language; self.words = words
    }
}

extension WordTranscript {
    /// Heard on the edited timeline, so a rough cut works on the timeline too (`TimelineRoughcut`).
    public var followsTimeline: Bool { ofEditedTimeline == true || words.contains { $0.source != nil } }
}

/// Terms that help recognition and correction (script terms, project + global vocab.txt).
public struct Vocabulary: Codable, Sendable, Equatable {
    public var terms: [String]
    public init(terms: [String] = []) { self.terms = terms }
}

public enum SpeechError: Error, Equatable, Sendable {
    case engineUnavailable(engine: String, reason: String)
    case modelMissing(engine: String, path: String)
    case permissionDenied(engine: String)
    case failed(engine: String, message: String)
    case budgetExceeded(service: String)
}

/// A speech-to-text engine. Implementations: AppleSpeechEngine, WhisperCppEngine (EditDaySpeech),
/// OpenAIWhisperEngine (EditDayServices, because it is network code).
public protocol SpeechEngine: Sendable {
    var id: String { get }
    /// `audio` is a 16 kHz mono WAV made by `AudioExtractor`.
    func transcribe(audio: URL, hints: Vocabulary) async throws(SpeechError) -> WordTranscript
}
