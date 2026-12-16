import EditDayCore
import Foundation
import Testing
@testable import EditDaySpeech

private let env = ProcessInfo.processInfo.environment
private let repoRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
private let ffmpeg = "/opt/homebrew/bin/ffmpeg"
private let simRaw = repoRoot.appendingPathComponent("refs/sim/raw.mp4")
/// Written by EditDayMediaTests.extractsSimForBakeoff (AudioExtractor); this target can't import EditDayMedia.
private let simWav = repoRoot.appendingPathComponent("workspace/bakeoff/sim.wav")
private let bakeoffDir = repoRoot.appendingPathComponent("workspace/bakeoff")
private let modelURL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".editday/models/ggml-large-v3-turbo.bin")

private let slow = env["EDITDAY_SLOW_TESTS"] == "1"
private let bakeoff = env["EDITDAY_BAKEOFF"] == "1"
private let haveRefs = FileManager.default.fileExists(atPath: simRaw.path) && FileManager.default.isExecutableFile(atPath: ffmpeg)
private let haveWhisper = FileManager.default.fileExists(atPath: modelURL.path) && ProcessRunner.locate("whisper-cli") != nil
private let simVocab = Vocabulary(terms: ["Ki", "SIM", "eSIM"])

/// 16 kHz mono WAV of `seconds` of the SIM clip from 9 s (it is silent before ~8.9 s) (from the AudioExtractor WAV when present).
private func simClip(seconds: Double) throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("editday-speech-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let out = dir.appendingPathComponent("clip.wav")
    let input = FileManager.default.fileExists(atPath: simWav.path) ? simWav : simRaw
    let p = Process()
    p.executableURL = URL(fileURLWithPath: ffmpeg)
    p.arguments = ["-hide_banner", "-loglevel", "error", "-y", "-ss", "9", "-i", input.path, "-t", String(seconds),
                   "-vn", "-ac", "1", "-ar", "16000", "-c:a", "pcm_s16le", out.path]
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    try p.run()
    p.waitUntilExit()
    try #require(p.terminationStatus == 0)
    return out
}

private func checkWords(_ t: WordTranscript, maxEnd: Double) {
    #expect(!t.words.isEmpty)
    var last = -1.0
    for w in t.words {
        #expect(w.end >= w.start)
        #expect(w.start >= last - 0.5)  // roughly monotonic
        #expect(w.end <= maxEnd + 0.5)
        last = w.start
    }
}

private func save(_ t: WordTranscript, as name: String) throws {
    try FileManager.default.createDirectory(at: bakeoffDir, withIntermediateDirectories: true)
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .sortedKeys]
    try enc.encode(t).write(to: bakeoffDir.appendingPathComponent(name))
}

@Suite(.serialized) struct EngineIntegrationTests {
    @Test(.enabled(if: slow && haveRefs && haveWhisper))
    func whisperTranscribesFiveSeconds() async throws {
        let clip = try simClip(seconds: 5)
        let log = clip.deletingLastPathComponent().appendingPathComponent("whisper.log")
        let t = try await WhisperCppEngine(modelPath: modelURL, logURL: log).transcribe(audio: clip, hints: simVocab)
        #expect(t.engine == "whisper")
        #expect(t.model == "ggml-large-v3-turbo")
        checkWords(t, maxEnd: 5)
    }

    @Test(.enabled(if: slow && haveRefs))
    func appleTranscribesFiveSeconds() async throws {
        let clip = try simClip(seconds: 5)
        do {
            let t = try await AppleSpeechEngine().transcribe(audio: clip, hints: simVocab)
            #expect(t.engine == "apple")
            checkWords(t, maxEnd: 5)
        } catch .permissionDenied {
            // Acceptable outcome in an unauthorized CLI context; recorded in the bake-off notes.
        }
    }

    // MARK: bake-off (manual): EDITDAY_SLOW_TESTS=1 (Media, makes sim.wav) then EDITDAY_BAKEOFF=1.

    @Test(.enabled(if: bakeoff && haveWhisper && FileManager.default.fileExists(atPath: simWav.path)))
    func bakeoffWhisper() async throws {
        let timing = env["EDITDAY_WHISPER_TIMING"].flatMap(WhisperTiming.init(rawValue:)) ?? .defaultTiming
        let engine = WhisperCppEngine(modelPath: modelURL, logURL: bakeoffDir.appendingPathComponent("whisper.log"),
                                      timing: timing)
        let clock = ContinuousClock.now
        var t = try await engine.transcribe(audio: simWav, hints: simVocab)
        let elapsed = ContinuousClock.now - clock
        t.source = "sim"
        let suffix = env["EDITDAY_WHISPER_TIMING"] == nil ? "" : ".\(timing.rawValue)"
        try save(t, as: "words.whisper\(suffix).json")
        try Data("whisper\(suffix) \(elapsed)\n".utf8).write(to: bakeoffDir.appendingPathComponent("time.whisper\(suffix).txt"))
        checkWords(t, maxEnd: 116)
    }

    @Test(.enabled(if: bakeoff && FileManager.default.fileExists(atPath: simWav.path)))
    func bakeoffApple() async throws {
        let clock = ContinuousClock.now
        var t = try await AppleSpeechEngine().transcribe(audio: simWav, hints: simVocab)
        let elapsed = ContinuousClock.now - clock
        t.source = "sim"
        try save(t, as: "words.apple.json")
        try Data("apple \(elapsed)\n".utf8).write(to: bakeoffDir.appendingPathComponent("time.apple.txt"))
        checkWords(t, maxEnd: 116)
    }
}
