import EditDayCore
import Foundation

/// OpenAI `whisper-1` word-timestamp transcription. Network code lives here (ADR 0012).
public struct OpenAIWhisperEngine: SpeechEngine {
    public static let service = "openai.whisper-1"
    public static let endpoint = URL(string: "https://api.openai.com/v1/audio/transcriptions")
    static let promptLimit = 800

    public let id = "openai"
    private let secrets: Secrets
    private let ledger: UsageLedger
    private let project: String?
    private let session: URLSession
    private let audioDuration: Double
    private let language: SpeechLanguage

    /// - Parameter audioDuration: seconds; drives the budget estimate and the ledger entry.
    public init(
        secrets: Secrets, ledger: UsageLedger, project: String?, session: URLSession = .shared, audioDuration: Double,
        language: SpeechLanguage = .english
    ) {
        self.secrets = secrets; self.ledger = ledger; self.project = project
        self.session = session; self.audioDuration = audioDuration; self.language = language
    }

    public func transcribe(audio: URL, hints: Vocabulary) async throws(SpeechError) -> WordTranscript {
        guard let key = secrets.value(for: "OPENAI_API_KEY") else {
            throw .engineUnavailable(engine: id, reason: "OPENAI_API_KEY not set")
        }
        guard let endpoint = Self.endpoint else { throw .failed(engine: id, message: "bad endpoint URL") }
        let minutes = audioDuration / 60
        let estimate = ledger.estimate(service: Self.service, units: minutes)
        do { try ledger.checkBudget(service: Self.service, estimatedUSD: estimate) } catch {
            if case .budgetExceeded = error { throw .budgetExceeded(service: Self.service) }
            throw .failed(engine: id, message: "usage ledger: \(error)")
        }
        let fileData: Data
        do { fileData = try Data(contentsOf: audio) } catch {
            throw .failed(engine: id, message: "cannot read \(audio.lastPathComponent): \(error.localizedDescription)")
        }

        let boundary = "editday-\(UUID().uuidString)"
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 300
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.multipartBody(
            boundary: boundary, prompt: Self.prompt(from: hints), filename: audio.lastPathComponent, file: fileData,
            language: language)

        let data: Data
        let response: URLResponse
        do { (data, response) = try await session.data(for: request) } catch {
            throw .failed(engine: id, message: Self.redact("request failed: \(error.localizedDescription)", key: key))
        }
        guard let http = response as? HTTPURLResponse else { throw .failed(engine: id, message: "non-HTTP response") }
        guard (200..<300).contains(http.statusCode) else {
            let detail = Self.apiMessage(data) ?? "no error body"
            throw .failed(engine: id, message: Self.redact("HTTP \(http.statusCode): \(detail)", key: key))
        }
        // The call is billed once the API answers 2xx, so record before parsing.
        do {
            try ledger.record(UsageEntry(
                project: project, service: Self.service, operation: "transcribe", units: minutes,
                unit: "minute", estCostUSD: estimate))
        } catch {
            throw .failed(engine: id, message: "transcribed but could not record usage: \(error)")
        }
        let words: [Word], spoken: SpeechLanguage
        do { (words, spoken) = try Self.parse(data, language: language) } catch {
            throw .failed(engine: id, message: "unparseable response: \(error.localizedDescription)")
        }
        guard !words.isEmpty else { throw .failed(engine: id, message: "no word timestamps in response") }
        return WordTranscript(engine: id, model: "whisper-1", language: spoken.code, words: words)
    }

    // MARK: - Request / response helpers

    static func prompt(from vocab: Vocabulary) -> String {
        var out = ""
        for term in vocab.terms where !term.isEmpty {
            let next = out.isEmpty ? term : out + ", " + term
            if next.count > promptLimit { break }
            out = next
        }
        return out
    }

    static func multipartBody(boundary: String, prompt: String, filename: String, file: Data, language: SpeechLanguage = .english) -> Data {
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        field("model", "whisper-1")
        field("response_format", "verbose_json")
        field("timestamp_granularities[]", "word")
        if !language.isAuto { field("language", language.base) }
        if !prompt.isEmpty { field("prompt", prompt) }
        let safeName = filename.replacingOccurrences(of: "\"", with: "_")
        body.append(Data((
            "--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(safeName)\"\r\n"
            + "Content-Type: audio/wav\r\n\r\n").utf8))
        body.append(file)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return body
    }

    private struct VerboseResponse: Decodable {
        struct W: Decodable { var word: String; var start: Double; var end: Double }
        var words: [W]?
        /// By name: "finnish".
        var language: String?
    }

    static func parse(_ data: Data, language: SpeechLanguage) throws -> (words: [Word], spoken: SpeechLanguage) {
        let decoded = try JSONDecoder().decode(VerboseResponse.self, from: data), words = decoded.words ?? []
        let spoken = language.isAuto ? SpeechLanguage(stored: decoded.language) : language
        // Without spaces its "words" are often single characters.
        guard spoken.writesSpaces else {
            return (UnspacedWords.words(from: words.map { .init(text: $0.word, start: $0.start, end: $0.end) }), spoken)
        }
        return (words.map { Word(text: $0.word, start: $0.start, end: $0.end) }, spoken)
    }

    private struct APIError: Decodable {
        struct Inner: Decodable { var message: String? }
        var error: Inner?
    }

    static func apiMessage(_ data: Data) -> String? {
        if let msg = (try? JSONDecoder().decode(APIError.self, from: data))?.error?.message { return msg }
        let text = String(decoding: data.prefix(200), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    static func redact(_ text: String, key: String) -> String {
        text.replacingOccurrences(of: key, with: "[redacted]")
    }
}
