import AVFoundation
import CoreMedia
import EditDayCore
import Foundation
import Speech

/// On-device transcription with macOS 26 `SpeechAnalyzer` + `SpeechTranscriber`.
public struct AppleSpeechEngine: SpeechEngine {
    public let id = "apple"
    public let locale: Locale

    public init(locale: Locale = Locale(identifier: "en-US")) {
        self.locale = locale
    }

    public func transcribe(audio: URL, hints: Vocabulary) async throws(SpeechError) -> WordTranscript {
        guard SpeechTranscriber.isAvailable else {
            throw .engineUnavailable(engine: id, reason: "SpeechTranscriber is not available on this device")
        }
        guard let resolved = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
            throw .engineUnavailable(engine: id, reason: "locale \(locale.identifier) not supported by SpeechTranscriber")
        }
        let transcriber = SpeechTranscriber(
            locale: resolved, transcriptionOptions: [], reportingOptions: [],
            attributeOptions: [.audioTimeRange, .transcriptionConfidence])

        try await ensureAssets(for: transcriber, locale: resolved)

        let file: AVAudioFile
        do {
            file = try AVAudioFile(forReading: audio)
        } catch {
            throw .failed(engine: id, message: "cannot open audio \(audio.path): \(error.localizedDescription)")
        }

        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let terms = Self.contextualStrings(hints)
        if !terms.isEmpty {
            let context = AnalysisContext()
            context.contextualStrings[.general] = terms
            do {
                try await analyzer.setContext(context)
            } catch {
                throw .failed(engine: id, message: "cannot set contextual strings: \(error.localizedDescription)")
            }
        }

        let collector = Task { () throws -> [AppleRun] in
            var runs: [AppleRun] = []
            for try await result in transcriber.results where result.isFinal {
                runs += Self.runs(of: result.text)
                runs.append(AppleRun(text: " ", start: nil, end: nil, confidence: nil))
            }
            return runs
        }

        do {
            try await analyzer.start(inputAudioFile: file, finishAfterFile: true)
        } catch {
            collector.cancel()
            throw Self.map(error, engine: id)
        }
        let runs: [AppleRun]
        do {
            runs = try await collector.value
        } catch {
            throw Self.map(error, engine: id)
        }
        return WordTranscript(engine: id, model: "SpeechTranscriber/\(resolved.identifier)",
                              language: resolved.identifier, words: AppleWordSplitter.words(from: runs))
    }

    private func ensureAssets(for transcriber: SpeechTranscriber, locale: Locale) async throws(SpeechError) {
        do {
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                try await request.downloadAndInstall()
            }
        } catch {
            throw .engineUnavailable(
                engine: id, reason: "speech assets for \(locale.identifier) unavailable: \(error.localizedDescription)")
        }
    }

    static func contextualStrings(_ hints: Vocabulary) -> [String] {
        var seen = Set<String>()
        return hints.terms
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    static func runs(of text: AttributedString) -> [AppleRun] {
        text.runs.map { run in
            let piece = String(text[run.range].characters)
            var start: Double?
            var end: Double?
            if let range = run.audioTimeRange, range.isValid, !range.isIndefinite {
                start = range.start.seconds
                end = range.end.seconds
            }
            return AppleRun(text: piece, start: start, end: end, confidence: run.transcriptionConfidence)
        }
    }

    static func map(_ error: any Error, engine: String) -> SpeechError {
        let ns = error as NSError
        let text = "\(ns.domain) \(ns.code): \(ns.localizedDescription)"
        if text.localizedCaseInsensitiveContains("authoriz") || text.localizedCaseInsensitiveContains("permission")
            || text.localizedCaseInsensitiveContains("not allowed")
        {
            return .permissionDenied(engine: engine)
        }
        return .failed(engine: engine, message: text)
    }
}
