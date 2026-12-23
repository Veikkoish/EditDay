import EditDayCore
import Foundation

/// Local whisper.cpp (`whisper-cli`) transcription with word timings.
public struct WhisperCppEngine: SpeechEngine {
    public let id = "whisper"
    public let modelPath: URL
    public let binary: URL?
    public let logURL: URL?
    public let timing: WhisperTiming
    /// Receives 0…1 while whisper-cli works through the recording.
    public let progress: (@Sendable (Double) -> Void)?

    /// - Parameters:
    ///   - binary: whisper-cli path; nil searches PATH, then /opt/homebrew/bin and /usr/local/bin.
    ///   - logURL: whisper-cli stdout/stderr are appended here (nil discards them).
    public init(modelPath: URL, binary: URL? = nil, logURL: URL? = nil, timing: WhisperTiming = .defaultTiming,
                progress: (@Sendable (Double) -> Void)? = nil) {
        self.modelPath = modelPath
        self.binary = binary
        self.logURL = logURL
        self.timing = timing
        self.progress = progress
    }

    /// `ggml-large-v3-turbo` from `ggml-large-v3-turbo.bin`.
    public var modelName: String { modelPath.deletingPathExtension().lastPathComponent }

    public func resolvedBinary() -> URL? {
        if let binary { return FileManager.default.isExecutableFile(atPath: binary.path) ? binary : nil }
        return ProcessRunner.locate("whisper-cli")
    }

    public func transcribe(audio: URL, hints: Vocabulary) async throws(SpeechError) -> WordTranscript {
        guard let exe = resolvedBinary() else {
            throw .engineUnavailable(engine: id, reason: "whisper-cli not found (brew install whisper-cpp)")
        }
        guard FileManager.default.fileExists(atPath: modelPath.path) else {
            throw .modelMissing(engine: id, path: modelPath.path)
        }
        guard FileManager.default.fileExists(atPath: audio.path) else {
            throw .failed(engine: id, message: "audio not found: \(audio.path)")
        }

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("editday-whisper-\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        } catch {
            throw .failed(engine: id, message: "cannot create temp dir: \(error.localizedDescription)")
        }
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let outBase = tmpDir.appendingPathComponent("out")

        var args = Self.arguments(model: modelPath, audio: audio, outBase: outBase, hints: hints, timing: timing,
                                  modelName: modelName)
        if progress != nil { args.append("-pp") }
        var onOutput: (@Sendable (Data) -> Void)?
        if let progress {
            onOutput = { data in
                if let done = Self.progress(in: String(decoding: data, as: UTF8.self)) { progress(done) }
            }
        }
        let status: Int32
        do {
            status = try await ProcessRunner.run(exe, arguments: args, logURL: logURL, onOutput: onOutput)
        } catch {
            throw .failed(engine: id, message: "cannot run whisper-cli: \(error.message)")
        }
        guard status == 0 else {
            throw .failed(engine: id, message: "whisper-cli exited with status \(status)" + logHint)
        }

        let jsonURL = outBase.appendingPathExtension("json")
        let words: [Word]
        do {
            let data = try Data(contentsOf: jsonURL)
            words = WhisperParser.withoutEcho(try WhisperParser.words(fromJSON: data, timing: timing), of: WhisperParser.prompt(for: hints))
        } catch {
            throw .failed(engine: id, message: "cannot parse whisper JSON: \(error.localizedDescription)" + logHint)
        }
        return WordTranscript(engine: id, model: modelName, language: "en", words: words)
    }

    /// The last "progress = 45%" in whisper-cli's output, as 0…1.
    static func progress(in output: String) -> Double? {
        output.matches(of: /progress\s*=\s*(\d+)%/).last.flatMap { Double($0.1) }.map { min(1, $0 / 100) }
    }

    private var logHint: String { logURL.map { " (see \($0.path))" } ?? "" }

    /// whisper-cli arguments. DTW needs flash attention off and a model preset name (`large.v3.turbo`), derived from the model file name.
    static func arguments(model: URL, audio: URL, outBase: URL, hints: Vocabulary, timing: WhisperTiming,
                          modelName: String) -> [String]
    {
        var args = ["-m", model.path, "-l", "en", "-f", audio.path, "-ojf", "-of", outBase.path, "-np"]
        if timing == .dtw, let preset = dtwPreset(forModelName: modelName) {
            args += ["-nfa", "-dtw", preset]  // DTW timestamps are all -1 with flash attention (whisper.cpp 1.8)
        }
        args += ["--prompt", WhisperParser.prompt(for: hints)]
        return args
    }

    /// `ggml-large-v3-turbo` → `large.v3.turbo`; nil for names whisper.cpp has no DTW preset for.
    static func dtwPreset(forModelName name: String) -> String? {
        let known = ["tiny", "tiny.en", "base", "base.en", "small", "small.en", "medium", "medium.en",
                     "large.v1", "large.v2", "large.v3", "large.v3.turbo"]
        var stem = name
        if stem.hasPrefix("ggml-") { stem.removeFirst(5) }
        let preset = stem.replacingOccurrences(of: "-", with: ".")
        return known.contains(preset) ? preset : nil
    }
}

extension WhisperTiming {
    /// DTW won the SIM bake-off: 4–5% of word time in detected silence vs 18–19% for token offsets / `-ml 1 -sow`,
    /// no words spanning pauses, onsets mostly within ±0.1 s of the audible start.
    public static let defaultTiming: WhisperTiming = .dtw
}
