import EditDayCore
import EditDayEval
import Foundation

public struct EvalSummary: Codable, Sendable, Equatable {
    public var report: EvalReport
    public var notes: [String]
    public var reportFile: String
    public var jsonFile: String
    public var markdown: String

    public var humanLines: [String] {
        let all = markdown.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var lines = all
        while lines.last == "" { lines.removeLast() }
        if lines.count > 30 {
            lines = Array(lines.prefix(28)) + ["… truncated, full report in \(reportFile)"]
        }
        return lines
    }
}

public struct Eval: Sendable {
    public var paths: EditDayPaths
    public init(paths: EditDayPaths) { self.paths = paths }

    struct TermsFile: Decodable { var terms: [String] }

    public func run(reference: URL, projectDir: URL) throws(PipelineError) -> EvalSummary {
        let store = ProjectStore(directory: projectDir)
        let project = try wrapStore { () throws(StoreError) in try store.load() }
        let fm = FileManager.default
        func exists(_ u: URL) -> Bool { fm.fileExists(atPath: u.path) }
        var notes: [String] = []

        let goldURL = reference.appendingPathComponent("transcript.gold.json")
        let gold: WordTranscript? = exists(goldURL) ? try TranscriptFiles.read(WordTranscript.self, goldURL) : nil
        if gold == nil { notes.append("no gold transcript (\(goldURL.path))") }

        let termsURL = reference.appendingPathComponent("terms.json")
        var terms: [String] = []
        if exists(termsURL) {
            if let file = try? JSONDecoder().decode(TermsFile.self, from: Data(contentsOf: termsURL)) {
                terms = file.terms
            } else if let list = try? JSONDecoder().decode([String].self, from: Data(contentsOf: termsURL)) {
                terms = list
            } else {
                notes.append("terms.json unreadable")
            }
        } else if gold != nil {
            notes.append("no terms.json; term accuracy skipped")
        }

        let normalize: @Sendable (String) -> String = { TextNormalizer.normalize($0) }
        let parsedScript = project.script.flatMap { TranscriptFiles.parseScript(projectDir: projectDir, path: $0.path) }
        var rows: [EngineRow] = []
        if let gold {
            let goldWords = gold.words.map(\.text)
            let raws = TranscriptFiles.rawFiles(projectDir: projectDir).sorted { $0.lastPathComponent < $1.lastPathComponent }
            for url in raws {
                guard let raw = try? TranscriptFiles.read(WordTranscript.self, url) else {
                    notes.append("skipped unreadable \(url.lastPathComponent)")
                    continue
                }
                let rawWER = WERMetric.compute(reference: goldWords, hypothesis: raw.words.map(\.text), normalize: normalize)
                var correctedWER: WERResult?
                var corrected = raw
                if let parsedScript {
                    let vocab = TranscriptFiles.vocabulary(projectDir: projectDir, paths: paths, script: parsedScript)
                    corrected = TranscriptCorrector.correct(raw, script: parsedScript, vocabulary: vocab).transcript
                    correctedWER = WERMetric.compute(reference: goldWords, hypothesis: corrected.words.map(\.text), normalize: normalize)
                }
                let termScores = terms.isEmpty ? [] : TermAccuracy.compute(
                    terms: terms, reference: goldWords, hypothesis: corrected.words.map(\.text), normalize: normalize)
                let id = url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "words.", with: "")
                rows.append(EngineRow(
                    engine: id, words: raw.words.count, werRaw: rawWER.wer, werCorrected: correctedWER?.wer,
                    termAccuracyPercent: TermAccuracy.percent(termScores), terms: termScores,
                    topSubstitutions: (correctedWER ?? rawWER).topSubstitutions))
            }
            if rows.isEmpty { notes.append("no derived/words.<engine>.json to evaluate; run fb transcribe") }
        }

        var captionReport: CaptionReport?
        let refCardsURL = reference.appendingPathComponent("captions.ref.json")
        let wordsURL = projectDir.appendingPathComponent(TranscriptFiles.wordsFile)
        if !exists(refCardsURL) {
            notes.append("no captions.ref.json; caption metrics skipped")
        } else if !exists(wordsURL) {
            notes.append("no derived/words.json; caption metrics skipped")
        } else {
            let refCards = try TranscriptFiles.read([CaptionCard].self, refCardsURL)
            let words = try TranscriptFiles.read(WordTranscript.self, wordsURL).words
            let capURL = projectDir.appendingPathComponent(TranscriptFiles.captionsFile)
            // captions.json is stale (indices into an older words.json) if words.json is newer: regroup.
            let fresh = exists(capURL)
                && (TranscriptFiles.mtime(capURL) ?? .distantPast) >= (TranscriptFiles.mtime(wordsURL) ?? .distantFuture)
            if exists(capURL), !fresh { notes.append("captions.json older than words.json; regrouped") }
            let ours = fresh ? try TranscriptFiles.read([CaptionCard].self, capURL) : CaptionGrouper.group(words)
            captionReport = CaptionMetrics.compute(reference: refCards, ours: ours, ourWords: words, normalize: normalize)
        }

        let report = EvalReport(reference: reference.path, engines: rows, captions: captionReport)
        let mdURL = projectDir.appendingPathComponent("eval/report.md")
        let jsonURL = projectDir.appendingPathComponent("eval/report.json")
        do { try EvalReportWriter.write(report, markdownTo: mdURL, jsonTo: jsonURL) } catch {
            throw .user("cannot write eval report: \(error.localizedDescription)")
        }
        var md = EvalReportWriter.markdown(report)
        if rows.isEmpty {
            var kept = md.split(separator: "\n", omittingEmptySubsequences: false).map(String.init).filter { !$0.hasPrefix("|") }
            let at = (kept.firstIndex { $0.hasPrefix("Reference:") } ?? 0) + 1
            kept.insert(contentsOf: ["", gold == nil ? "WER / term accuracy: no gold transcript" : "WER / term accuracy: no engine transcripts"], at: at)
            md = kept.joined(separator: "\n")
        }
        if !notes.isEmpty { md += "\nNotes:\n" + notes.map { "- \($0)" }.joined(separator: "\n") + "\n" }
        do { try Data(md.utf8).write(to: mdURL, options: .atomic) } catch {
            throw .user("cannot write eval report: \(error.localizedDescription)")
        }
        return EvalSummary(report: report, notes: notes, reportFile: "eval/report.md", jsonFile: "eval/report.json", markdown: md)
    }
}
