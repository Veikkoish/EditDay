import EditDayCore
import EditDayEval
import EditDayGraphics
import EditDayMedia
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
            // The Phase 5 scores sit near the end of the report; keep them visible when it is cut short.
            let scores = (report.cutawayTiming?.markdownLines ?? []) + (report.broll?.markdownLines ?? [])
            let kept = scores.filter { !$0.isEmpty }
            let head = lines.prefix(28 - kept.count).filter { !kept.contains($0) }
            lines = head + kept + ["… truncated, full report in \(reportFile)"]
        }
        return lines
    }
}

public struct Eval: Sendable {
    public var paths: EditDayPaths
    public init(paths: EditDayPaths) { self.paths = paths }

    struct TermsFile: Decodable { var terms: [String] }

    /// `broll` (a finished vertical edit) and `footage` (the folder its cutaways came from) add the B-roll match score.
    /// `cutawayRef` scores cutaway timing against that file instead of `<reference>/cutaways.ref.json`.
    public func run(reference: URL, projectDir: URL, broll: URL? = nil,
                    footage: URL? = nil, cutawayRef: URL? = nil) async throws(PipelineError) -> EvalSummary {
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
            if rows.isEmpty { notes.append("no derived/words.<engine>.json to evaluate; run eday transcribe") }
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

        let loudness = try await loudnessReport(project: project, projectDir: projectDir, notes: &notes)
        let cuts = try cutsReport(project: project, reference: reference, notes: &notes)
        let safeZones = try safeZoneReport(project: project, projectDir: projectDir, notes: &notes)
        let timing = await cutawayTimingReport(project: project, reference: reference, projectDir: projectDir,
                                               cutawayRef: cutawayRef, notes: &notes)
        var brollScore: BrollReport?
        if let broll, let footage { brollScore = try await brollReport(edit: broll, footage: footage, notes: &notes) }
        let report = EvalReport(reference: reference.path, engines: rows, captions: captionReport, loudness: loudness,
                                cuts: cuts, safeZones: safeZones, cutawayTiming: timing, broll: brollScore)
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

    /// Every caption the renderer would draw, rasterized and checked against each platform's safe zone.
    /// Captions come from `RenderInputs`, the same loader `eday render` and the app preview use.
    func safeZoneReport(project: Project, projectDir: URL, notes: inout [String]) throws(PipelineError) -> SafeZoneReport? {
        let wordsURL = projectDir.appendingPathComponent(TranscriptFiles.wordsFile)
        guard FileManager.default.fileExists(atPath: wordsURL.path) else {
            notes.append("no derived/words.json; safe zones skipped")
            return nil
        }
        let inputs = try RenderInputs.load(project: project, projectDir: projectDir)
        let style = inputs.style
        let timeline = inputs.timeline
        guard timeline.width > 0, timeline.height > 0 else {
            notes.append("invalid project format; safe zones skipped")
            return nil
        }
        let platforms: [Platform]
        do { platforms = try PlatformLoader.loadAll() } catch { throw .user("cannot load platform safe zones: \(error)") }
        let rects = CaptionBounds.normalized(timeline: timeline, style: style, placement: inputs.captionPlacement)
        let frames = zip(timeline.captions, rects).map { CaptionFrame(text: $0.text, start: $0.start, rect: $1) }
        return SafeZoneCheck.evaluate(captions: frames, graphics: GraphicFrames.frames(timeline: timeline), platforms: platforms)
    }

    /// Final-render loudness vs the raw talent source. Uses `derived/render.json` only when it records a final
    /// render of the current project version; otherwise measures the newest final render file for that version
    /// (`renders/*-v<N>.mp4`, previews excluded). Preview renders never count.
    func loudnessReport(project: Project, projectDir: URL, notes: inout [String]) async throws(PipelineError) -> LoudnessReport? {
        let fm = FileManager.default
        var out: Loudness?
        var gain: Double?
        var renderFile: URL?
        let recordURL = projectDir.appendingPathComponent(RenderProject.recordFile)
        if fm.fileExists(atPath: recordURL.path), let record = try? TranscriptFiles.read(RenderRecord.self, recordURL),
           record.preset == "final", record.matches(project, projectDir: projectDir),
           fm.fileExists(atPath: record.report.file.path), let o = record.report.loudnessOut {
            out = o; gain = record.report.gainDB; renderFile = record.report.file
        } else if let latest = Self.latestFinalRender(projectDir: projectDir, version: project.version) {
            do { out = try await LoudnessMeter.measure(file: latest) } catch { throw .audio(error) }
            renderFile = latest
        }
        guard let out, let renderFile else {
            notes.append("no final render for v\(project.version); loudness skipped (run eday render)")
            return nil
        }
        guard let src = project.sources.first(where: { $0.role == .talent }) ?? project.sources.first else {
            notes.append("no source; loudness skipped")
            return nil
        }
        let input: Loudness
        do { input = try await LoudnessMeter.measure(file: projectDir.appendingPathComponent(src.path)) } catch { throw .audio(error) }
        return LoudnessCheck.evaluate(
            inputLUFS: input.integratedLUFS, inputTruePeak: input.truePeakDBTP, outputLUFS: out.integratedLUFS,
            outputTruePeak: out.truePeakDBTP, gainDB: gain, file: RenderProject.display(renderFile, projectDir: projectDir))
    }

    /// Newest `renders/*-v<version>.mp4|mov` that is not a preview.
    static func latestFinalRender(projectDir: URL, version: Int) -> URL? {
        let dir = projectDir.appendingPathComponent("renders", isDirectory: true)
        let urls = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return urls.filter { u in
            let ext = u.pathExtension.lowercased()
            return (ext == "mp4" || ext == "mov") && u.deletingPathExtension().lastPathComponent.hasSuffix("-v\(version)")
        }.max { (TranscriptFiles.mtime($0) ?? .distantPast) < (TranscriptFiles.mtime($1) ?? .distantPast) }
    }

    /// Kept raw-time ranges of the project vs `<reference>/cuts.ref.json`.
    func cutsReport(project: Project, reference: URL, notes: inout [String]) throws(PipelineError) -> CutReport? {
        let url = reference.appendingPathComponent("cuts.ref.json")
        guard FileManager.default.fileExists(atPath: url.path) else {
            notes.append("no cuts.ref.json; cut agreement skipped")
            return nil
        }
        let ref = try TranscriptFiles.read(CutsReference.self, url)
        guard let src = project.sources.first(where: { $0.id == ref.source }) else {
            notes.append("cuts.ref.json source '\(ref.source)' not in project; cut agreement skipped")
            return nil
        }
        let whole = project.cuts.isEmpty
        let ours = whole ? [0...src.duration] : TimelineMap(cuts: project.cuts).keptRanges(for: src.id)
        return CutAgreement.compute(
            ours: ours, reference: ref.ranges, duration: src.duration, source: src.id,
            unmatchedEditWords: ref.unmatchedEditWords, wholeSource: whole)
    }
}
