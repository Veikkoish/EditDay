import EditDayCore
import Foundation
import Testing
@testable import EditDayServices

/// URLProtocol fake. Handlers are keyed by the Authorization header (unique per test), so tests run in parallel.
final class FakeOpenAIProtocol: URLProtocol, @unchecked Sendable {
    struct Captured: Sendable { var request: URLRequest; var body: Data }
    nonisolated(unsafe) static var handlers: [String: @Sendable (Captured) -> (Int, Data)] = [:]
    nonisolated(unsafe) static var captured: [String: [Captured]] = [:]
    static let lock = NSLock()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buf = [UInt8](repeating: 0, count: 65536)
            while stream.hasBytesAvailable {
                let n = stream.read(&buf, maxLength: buf.count)
                if n <= 0 { break }
                body.append(buf, count: n)
            }
            stream.close()
        }
        let auth = request.value(forHTTPHeaderField: "Authorization") ?? ""
        let cap = Captured(request: request, body: body)
        Self.lock.lock()
        Self.captured[auth, default: []].append(cap)
        let handler = Self.handlers[auth]
        Self.lock.unlock()
        let (status, data) = handler?(cap) ?? (500, Data())
        let resp = HTTPURLResponse(url: request.url ?? URL(fileURLWithPath: "/"), statusCode: status, httpVersion: nil, headerFields: nil)
        if let resp { client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed) }
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

struct EngineFixture {
    let key = "sk-test-\(UUID().uuidString)"
    let paths: EditDayPaths
    let audio: URL
    let session: URLSession

    init(status: Int = 200, body: String = EngineFixture.okBody) throws {
        paths = try makeTempHome()
        audio = paths.home.appendingPathComponent("a.wav")
        try Data("RIFFfakewavdata".utf8).write(to: audio)
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [FakeOpenAIProtocol.self]
        session = URLSession(configuration: cfg)
        let auth = "Bearer \(key)"
        FakeOpenAIProtocol.lock.lock()
        FakeOpenAIProtocol.handlers[auth] = { _ in (status, Data(body.utf8)) }
        FakeOpenAIProtocol.lock.unlock()
    }

    static let okBody = #"{"task":"transcribe","language":"english","text":"Hi Ki","words":[{"word":"Hi","start":0.0,"end":0.4},{"word":"Ki","start":0.5,"end":0.9}]}"#

    var requests: [FakeOpenAIProtocol.Captured] {
        FakeOpenAIProtocol.lock.lock(); defer { FakeOpenAIProtocol.lock.unlock() }
        return FakeOpenAIProtocol.captured["Bearer \(key)"] ?? []
    }

    func engine(config: Config = Config(), withKey: Bool = true, duration: Double = 120) -> (OpenAIWhisperEngine, UsageLedger) {
        let ledger = UsageLedger(paths: paths, config: config, pricing: testPricing)
        let secrets = Secrets(environment: withKey ? ["OPENAI_API_KEY": key] : [:], paths: paths)
        return (OpenAIWhisperEngine(secrets: secrets, ledger: ledger, project: "proj", session: session, audioDuration: duration), ledger)
    }
}

@Suite struct OpenAIWhisperEngineTests {
    @Test func requestShapeAndParsing() async throws {
        let fx = try EngineFixture()
        let (engine, ledger) = fx.engine()
        let t = try await engine.transcribe(audio: fx.audio, hints: Vocabulary(terms: ["Ki", "eSIM"]))
        #expect(t.engine == "openai")
        #expect(t.model == "whisper-1")
        #expect(t.language == "en")
        #expect(t.words == [Word(text: "Hi", start: 0, end: 0.4), Word(text: "Ki", start: 0.5, end: 0.9)])

        let req = try #require(fx.requests.first)
        #expect(fx.requests.count == 1)
        #expect(req.request.httpMethod == "POST")
        #expect(req.request.url?.absoluteString == "https://api.openai.com/v1/audio/transcriptions")
        #expect(req.request.value(forHTTPHeaderField: "Authorization") == "Bearer \(fx.key)")
        #expect(req.request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("multipart/form-data; boundary=") == true)
        #expect(req.request.timeoutInterval == 300)
        let body = String(decoding: req.body, as: UTF8.self)
        for expected in [
            "name=\"model\"\r\n\r\nwhisper-1", "name=\"response_format\"\r\n\r\nverbose_json",
            "name=\"timestamp_granularities[]\"\r\n\r\nword", "name=\"language\"\r\n\r\nen",
            "name=\"prompt\"\r\n\r\nKi, eSIM", "name=\"file\"; filename=\"a.wav\"", "RIFFfakewavdata",
        ] { #expect(body.contains(expected), "missing \(expected)") }

        let entries = try ledger.entries()
        #expect(entries.count == 1)
        #expect(entries[0].service == "openai.whisper-1")
        #expect(entries[0].operation == "transcribe")
        #expect(entries[0].unit == "minute")
        #expect(entries[0].units == 2)
        #expect(entries[0].project == "proj")
        #expect(abs(entries[0].estCostUSD - 0.012) < 1e-9)
    }

    @Test func promptIsCapped() {
        let terms = (0..<500).map { "term\($0)" }
        let p = OpenAIWhisperEngine.prompt(from: Vocabulary(terms: terms))
        #expect(p.count <= 800)
        #expect(p.hasPrefix("term0, term1"))
    }

    @Test func missingKey() async throws {
        let fx = try EngineFixture()
        let (engine, ledger) = fx.engine(withKey: false)
        await #expect(throws: SpeechError.engineUnavailable(engine: "openai", reason: "OPENAI_API_KEY not set")) {
            try await engine.transcribe(audio: fx.audio, hints: Vocabulary())
        }
        #expect(fx.requests.isEmpty)
        #expect(try ledger.entries().isEmpty)
    }

    @Test func budgetExceededMakesNoRequest() async throws {
        let fx = try EngineFixture()
        let (engine, ledger) = fx.engine(config: Config(budgets: ["openai.whisper-1": 0.001]))
        await #expect(throws: SpeechError.budgetExceeded(service: "openai.whisper-1")) {
            try await engine.transcribe(audio: fx.audio, hints: Vocabulary())
        }
        #expect(fx.requests.isEmpty)
        #expect(try ledger.entries().isEmpty)
    }

    @Test func httpErrorUsesAPIMessageAndHidesKey() async throws {
        let fx = try EngineFixture(status: 401, body: #"{"error":{"message":"Incorrect API key provided: \#("sk-test-x")"}}"#)
        let (engine, ledger) = fx.engine()
        do {
            _ = try await engine.transcribe(audio: fx.audio, hints: Vocabulary())
            Issue.record("expected failure")
        } catch {
            guard case .failed(let name, let message) = error else { Issue.record("wrong error \(error)"); return }
            #expect(name == "openai")
            #expect(message.contains("401"))
            #expect(message.contains("Incorrect API key provided"))
            #expect(!message.contains(fx.key))
        }
        #expect(try ledger.entries().isEmpty)
    }

    @Test func parseFailureStillRecordsUsage() async throws {
        let fx = try EngineFixture(body: "not json")
        let (engine, ledger) = fx.engine()
        await #expect(throws: SpeechError.self) {
            try await engine.transcribe(audio: fx.audio, hints: Vocabulary())
        }
        #expect(try ledger.entries().count == 1)
    }

    @Test func emptyWordsThrowsAndRecordsUsage() async throws {
        let fx = try EngineFixture(body: #"{"text":"hi"}"#)
        let (engine, ledger) = fx.engine()
        await #expect(throws: SpeechError.failed(engine: "openai", message: "no word timestamps in response")) {
            try await engine.transcribe(audio: fx.audio, hints: Vocabulary())
        }
        #expect(try ledger.entries().count == 1)
    }

    @Test func redactsKeyEcho() {
        #expect(OpenAIWhisperEngine.redact("bad sk-abc here", key: "sk-abc") == "bad [redacted] here")
    }
}
