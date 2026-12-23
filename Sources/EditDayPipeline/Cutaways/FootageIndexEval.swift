import EditDayCore
import EditDayEval
import EditDayVision
import Foundation

/// Cutaway-timing and B-roll scoring for `eday eval`.
extension Eval {
    static let cutawaysRefFile = "cutaways.ref.json"

    /// Scores our cutaways against the face-absent runs of the reference edit, or against `cutawayRef` when given.
    /// The runs come from `cutawayRef`, else `<reference>/cutaways.ref.json`, else they are computed from
    /// `<reference>/edit.mov` and cached in `<project>/eval/`. The reference folder is never written to.
    func cutawayTimingReport(project: Project, reference: URL, projectDir: URL, cutawayRef: URL? = nil,
                             notes: inout [String]) async -> CutawayTimingReport? {
        let fm = FileManager.default
        let cardsURL = reference.appendingPathComponent("captions.ref.json")
        let edit = reference.appendingPathComponent("edit.mov")
        var refURL = cutawayRef ?? reference.appendingPathComponent(Self.cutawaysRefFile)
        let cached = projectDir.appendingPathComponent("eval/\(Self.cutawaysRefFile)")
        if cutawayRef == nil, !fm.fileExists(atPath: refURL.path), fm.fileExists(atPath: cached.path),
           (TranscriptFiles.mtime(cached) ?? .distantPast) >= (TranscriptFiles.mtime(edit) ?? .distantFuture) {
            refURL = cached
        }
        guard cutawayRef != nil || fm.fileExists(atPath: refURL.path) || fm.fileExists(atPath: edit.path) else {
            notes.append("no cutaways.ref.json or edit.mov; cutaway timing skipped")
            return nil
        }
        guard fm.fileExists(atPath: cardsURL.path) else {
            notes.append("no captions.ref.json; cutaway timing skipped")
            return nil
        }
        let ref: CutawaysReference
        if cutawayRef != nil || fm.fileExists(atPath: refURL.path) {
            guard let read = try? TranscriptFiles.read(CutawaysReference.self, refURL) else {
                notes.append("\(refURL.lastPathComponent) missing or unreadable; cutaway timing skipped")
                return nil
            }
            ref = read
        } else {
            let faces: FacePresence.Result
            do { faces = try await FacePresence.ranges(url: edit, fps: 5) } catch {
                notes.append("cannot detect faces in \(edit.path) (\(error.localizedDescription)); cutaway timing skipped")
                return nil
            }
            ref = CutawaysReference(fps: 5, minDuration: 0.5, duration: (faces.duration * 100).rounded() / 100,
                                    runs: CutawaysReference.absentRuns(present: faces.present, duration: faces.duration, minDuration: 0.5))
            do {
                try fm.createDirectory(at: cached.deletingLastPathComponent(), withIntermediateDirectories: true)
                let enc = JSONEncoder()
                enc.outputFormatting = [.prettyPrinted, .sortedKeys]
                try enc.encode(ref).write(to: cached, options: .atomic)
            } catch { notes.append("cannot write \(cached.path): \(error.localizedDescription)") }
        }
        guard let cards = try? TranscriptFiles.read([CaptionCard].self, cardsURL),
              let content = try? SessionContent.load(project: project, projectDir: projectDir) else {
            notes.append("captions.ref.json or the project's render inputs unreadable; cutaway timing skipped")
            return nil
        }
        guard !content.transcript.isEmpty else {
            notes.append("no derived/words.json; cutaway timing skipped")
            return nil
        }
        let kept = content.transcript.filter(\.kept).sorted { ($0.outputStart ?? 0) < ($1.outputStart ?? 0) }
        let ours: [ClosedRange<Int>] = content.timeline.cutaways.compactMap { c in
            let under = kept.filter { w in
                guard let s = w.outputStart, let e = w.outputEnd else { return false }
                return (s + e) / 2 >= c.outputStart && (s + e) / 2 < c.outputEnd
            }.map(\.index)
            guard let lo = under.min(), let hi = under.max() else { return nil }
            return lo...hi
        }
        return CutawayMetrics.compute(runs: ref.runs, refCards: cards, ourWords: kept.map { ($0.index, $0.text) }, ourCutaways: ours)
    }

    /// Matches 1 fps frames of `edit` against the index of `footage` (dHash), then queries the search with each
    /// matched non-face frame's OCR words.
    /// Read-only towards the index: nil (with a note) when nothing under `footage` is indexed.
    func brollReport(edit: URL, footage: URL, notes: inout [String]) async throws(PipelineError) -> BrollReport? {
        let index = FootageIndex(paths: paths)
        let file: FootageIndexFile
        do throws(FootageIndexError) {
            file = try await BlockingIO.run { _ throws(FootageIndexError) in
                let root = FootageIndex.normalizedDir(footage)
                return FootageIndexFile(entries: try index.load().entries.filter { FootageIndex.contains(dir: root, path: $0.path) })
            }
        } catch {
            throw .user(error.message)
        }
        guard !file.entries.isEmpty else {
            notes.append("run eday broll index --dir \(footage.path)")
            return nil
        }
        struct Frame: Sendable { var hash: UInt64; var face: Bool; var words: [String] }
        let sampled: FrameSampler.Result<Frame>
        do {
            sampled = try await FrameSampler.sample(url: edit, every: 1, maxSide: 960) { image in
                let face = await FacePresence.hasFace(image)
                return Frame(hash: PerceptualHash.dHash(image), face: face,
                             words: face ? [] : await FrameText.words(image, excluding: 0.55...0.85))
            }
        } catch {
            throw .user("cannot sample \(edit.path): \(error.localizedDescription)")
        }
        let nonFace = sampled.samples.filter { !$0.value.face }.map(\.value)
        return Self.scoreBroll(edit: edit.lastPathComponent, index: file, frames: sampled.samples.count,
                               nonFace: nonFace.map { ($0.hash, $0.words) })
    }

    static func scoreBroll(edit: String, index: FootageIndexFile, frames: Int,
                           nonFace: [(hash: UInt64, words: [String])], maxDistance: Int = 10) -> BrollReport {
        // Near-flat frames hash to almost all zeros or ones and would match any other flat frame.
        func usable(_ h: UInt64) -> Bool { (6...58).contains(h.nonzeroBitCount) }
        var samples: [(path: String, t: Double, hashes: [UInt64])] = []
        for e in index.entries {
            for s in e.samples {
                let hashes = ([s.dhash] + (s.crops ?? [])).compactMap(PerceptualHash.parse).filter(usable)
                if !hashes.isEmpty { samples.append((e.path, s.t, hashes)) }
            }
        }
        let searcher = FootageSearcher(index: index)
        var matched = 0, queries = 0, noText = 0, hits = 0
        for frame in nonFace where usable(frame.hash) {
            // Every sample within the threshold is an acceptable answer: a static screen repeats for many seconds.
            let close = samples.filter { s in s.hashes.contains { PerceptualHash.hamming($0, frame.hash) <= maxDistance } }
            guard !close.isEmpty else { continue }
            matched += 1
            guard !frame.words.isEmpty else { noText += 1; continue }
            queries += 1
            let top = searcher.search(frame.words.joined(separator: " "), limit: 3)
            if top.contains(where: { h in close.contains { $0.path == h.path && $0.t >= h.start - 2 && $0.t <= h.end + 2 } }) { hits += 1 }
        }
        return BrollReport(edit: edit, indexedFiles: index.entries.count, frames: frames, nonFaceSeconds: nonFace.count,
                           matchedSeconds: matched, queries: queries, skippedNoText: noText, hitsAt3: hits)
    }
}
