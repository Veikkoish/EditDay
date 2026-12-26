import EditDayCore
import EditDayGraphics
import EditDayMedia
import Foundation

/// Timeline and inspector edits. All are strict (`edit(expected:)`): one gesture, one version, never rebased.
extension ProjectSession {
    /// Writes a cutaway drag's word anchors. `command` is `cutaway-move` or `cutaway-trim`.
    @discardableResult
    public func setCutawayRange(id: String, proposal: CutawayDrag.Proposal, command: String,
                                expected: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        try await edit(command: command, expected: expected) { project, content throws(PipelineError) in
            let i = try Self.cutawayIndex(id, in: project)
            guard let words = content.inputs.words?.words, words.indices.contains(proposal.startWord),
                  words.indices.contains(proposal.endWord), proposal.startWord <= proposal.endWord
            else { throw Self.transcriptChanged }
            project.cutaways[i] = CutawayDrag.apply(proposal, to: project.cutaways[i])
            project.cutaways[i].manualRange = nil
            project.cutaways[i].motionRange = nil
            project.cutaways[i].mediaOffset = 0
            return "cutaway \(id): words \(proposal.startWord)–\(proposal.endWord)"
        }
    }

    /// Replaces a photo or video cutaway's asset (copied into the project if needed). A photo ↔ video swap changes
    /// the kind. `crop` and `in` are dropped (they belong to the old file); `motion` is dropped for a video.
    /// The file is copied before the version check, so a stale swap can leave an unused copy in `assets/<kind>/`.
    @discardableResult
    public func swapCutawayAsset(id: String, file: URL,
                                 expected: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        guard let current = snapshot.project.cutaways.first(where: { $0.id == id }) else {
            throw .user("no cutaway '\(id)'")
        }
        guard current.kind != .motion else { throw .user("a motion piece has no asset to swap") }
        let dir = directory
        let asset = try await io.run { () throws(PipelineError) in
            try CutawayEdit(paths: EditDayPaths()).importAsset(file, kind: nil, projectDir: dir)
        }
        return try await edit(command: "cutaway-swap", expected: expected) { project, _ throws(PipelineError) in
            let i = try Self.cutawayIndex(id, in: project)
            var c = project.cutaways[i]
            guard c.kind != .motion else { throw .user("a motion piece has no asset to swap") }
            c.kind = CutawayKind(rawValue: asset.kind)
            c.asset = asset.relative
            c.mediaOffset = 0
            c.motionRange = nil
            c.stabilize = nil
            if asset.kind != "photo" { c.motion = nil }
            if var params = c.params?.objectValue {
                params["crop"] = nil
                params["in"] = nil
                c.params = params.isEmpty ? nil : .object(params)
            }
            project.cutaways[i] = c
            return "cutaway \(id): \(asset.kind) \(asset.relative)"
        }
    }

    /// Removes a cutaway (its asset file stays; undo needs it). Command `cutaway remove`, as `eday`.
    @discardableResult
    public func removeCutaway(id: String, expected: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        try await edit(command: "cutaway remove", expected: expected) { project, _ throws(PipelineError) in
            let i = try Self.cutawayIndex(id, in: project)
            project.cutaways.remove(at: i)
            return "removed cutaway \(id)"
        }
    }

    /// Replaces a cutaway's `params` (crop; motion template, backdrop, values). Motion params are validated
    /// against the template first, so an inspector edit cannot leave a piece that does not render.
    @discardableResult
    public func setCutawayParams(id: String, params: JSONValue,
                                 expected: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        let dir = directory
        return try await edit(command: "cutaway-params", expected: expected) { project, content throws(PipelineError) in
            let i = try Self.cutawayIndex(id, in: project)
            var c = project.cutaways[i]
            guard params.objectValue != nil else { throw .user("cutaway params must be an object") }
            c.params = params
            if c.kind == .motion {
                var inputs = content.inputs
                inputs.project = project
                do throws(PipelineError) {
                    _ = try MotionPieces.resolve(c, inputs: inputs, projectDir: dir,
                                                 templates: MotionRenderers.templatesDirectory,
                                                 backend: MotionRenderers.defaultBackend)
                } catch {
                    throw .user("cutaway \(id): \(error.message)")
                }
            }
            project.cutaways[i] = c
            return "cutaway \(id): params"
        }
    }

    /// Commits a cut-edge drag: one word range removed (`cut`) or restored (`restore`).
    @discardableResult
    public func applyCutEdge(_ change: CutEdgeDrag.Change, wordsDigest: String?,
                             expected: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        let range: ClosedRange<Int>, command: String
        switch change {
        case .remove(let r): (range, command) = (r, "cut")
        case .restore(let r): (range, command) = (r, "restore")
        }
        return try await edit(command: command, expected: expected) { project, content throws(PipelineError) in
            guard content.wordsDigest == wordsDigest else { throw Self.transcriptChanged }
            let words = try Self.words(content, range), before = project
            let cuts = TimelineBuilder.effectiveCuts(project)
            switch change {
            case .remove:
                project.cuts = CutEditor.removeWords(range, words: words, cuts: cuts, sourceId: content.sourceId)
            case .restore:
                let duration = project.sources.first { $0.id == content.sourceId }?.duration
                project.cuts = CutEditor.restoreWords(range, words: words, cuts: cuts, sourceId: content.sourceId,
                                                      sourceDuration: duration, durations: Self.durations(project))
            }
            PrecisionPicture.rippleTranscript(&project, from: before)
            let verb = command == "cut" ? "cut" : "restored"
            return "\(verb) words \(range.lowerBound)–\(range.upperBound): \"\(Self.excerpt(words, range))\""
        }
    }

    // MARK: - Captions

    /// Splits grouped card `card` before word index `beforeWord`. Command `caption-split`.
    @discardableResult
    public func splitCaption(card: Int, beforeWord: Int, wordsDigest: String?,
                             expected: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        try await edit(command: "caption-split", expected: expected) { project, content throws(PipelineError) in
            guard content.wordsDigest == wordsDigest else { throw Self.transcriptChanged }
            let grouped = content.inputs.detailed.cards
            guard ![card].contains(where: {
                grouped.indices.contains($0) && project.captions.suppressed.contains(grouped[$0].originKey)
            }) else { throw .user("A manually timed caption cannot be regrouped by word.") }
            guard let boundaries = Self.splitBoundaries(card: card, beforeWord: beforeWord, project: project, content: content)
            else { throw .user("cannot split caption \(card) there (each half needs a word that is still in the video)") }
            let cards = content.inputs.detailed.cards
            let before = project.captions.overrides
            project.captions.overrides = CaptionOverrides.clearing(card: card, in: before, cards: cards)
            project.captions.boundaries = boundaries
            let note = project.captions.overrides.count < before.count ? "; its text override was cleared" : ""
            return "caption \(card): split before word \(beforeWord)\(note)"
        }
    }

    /// Merges grouped cards `card` and `card + 1`. Command `caption-merge`.
    @discardableResult
    public func mergeCaption(card: Int, wordsDigest: String?,
                             expected: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        try await edit(command: "caption-merge", expected: expected) { project, content throws(PipelineError) in
            guard content.wordsDigest == wordsDigest else { throw Self.transcriptChanged }
            let grouped = content.inputs.detailed.cards
            guard ![card, card + 1].contains(where: {
                grouped.indices.contains($0) && project.captions.suppressed.contains(grouped[$0].originKey)
            }) else { throw .user("A manually timed caption cannot be regrouped by word.") }
            let cards = content.inputs.detailed.cards
            guard let words = content.inputs.words?.words,
                  let boundaries = CaptionBoundaries.merging(card: card, cards: cards, words: words,
                                                             in: project.captions.boundaries)
            else { throw .user("there is no caption after \(card) to merge with") }
            let before = project.captions.overrides
            let first = CaptionOverrides.clearing(card: card, in: before, cards: cards)
            project.captions.overrides = CaptionOverrides.clearing(card: card + 1, in: first, cards: cards)
            project.captions.boundaries = boundaries
            let note = project.captions.overrides.count < before.count ? "; text overrides of both were cleared" : ""
            return "caption \(card): merged with \(card + 1)\(note)"
        }
    }

    /// Boundaries for a split that leaves both halves visible, or nil (bad word, or a half would be dropped).
    static func splitBoundaries(card: Int, beforeWord: Int, project: Project,
                                content: SessionContent) -> [Captions.Boundary]? {
        let inputs = content.inputs
        guard let words = inputs.words,
              let boundaries = CaptionBoundaries.splitting(card: card, beforeWord: beforeWord, cards: inputs.detailed.cards,
                                                           words: words.words, in: project.captions.boundaries)
        else { return nil }
        // Without overrides: a hidden card must not make the visibility check fail.
        var trial = project
        trial.cutaways = []
        trial.captions.overrides = []
        trial.captions.boundaries = boundaries
        let after = TimelineBuilder.buildDetailed(project: trial, words: words, captions: inputs.cards, style: inputs.style)
        guard after.cards.count == inputs.detailed.cards.count + 1,
              after.captionCards.contains(card), after.captionCards.contains(card + 1) else { return nil }
        return boundaries
    }

    /// Whether `splitCaption(card:beforeWord:)` would be accepted for `content` (for enabling UI).
    public static func canSplit(card: Int, beforeWord: Int, content: SessionContent) -> Bool {
        splitBoundaries(card: card, beforeWord: beforeWord, project: content.inputs.project, content: content) != nil
    }

    static func cutawayIndex(_ id: String, in project: Project) throws(PipelineError) -> Int {
        guard let i = project.cutaways.firstIndex(where: { $0.id == id }) else { throw .user("no cutaway '\(id)'") }
        return i
    }
}

/// The session state one UI refresh needs, read in a single actor hop so base and content belong together.
public struct SessionState: Sendable {
    public var base: EditBase
    public var title: String
    public var content: SessionContent
    public var history: HistoryState
}

/// How a motion cutaway's cached render relates to its current spec.
public struct MotionStatus: Sendable, Equatable {
    /// No cached file exists for the current hash: the preview shows an older render (or nothing).
    public var stale: Bool
    /// Cue notes (dropped cues), or why the piece cannot render.
    public var notes: [String]
}

extension ProjectSession {
    public func state() -> SessionState {
        SessionState(base: EditBase(snapshot), title: snapshot.project.title, content: content, history: historyState)
    }

    /// Status per motion cutaway id. Hashes template pages: call off the main actor, once per content version.
    public static func motionStatus(content: SessionContent, projectDir: URL) -> [String: MotionStatus] {
        var out: [String: MotionStatus] = [:]
        for c in content.inputs.project.cutaways where c.kind == .motion {
            do throws(PipelineError) {
                let piece = try MotionPieces.resolve(c, inputs: content.inputs, projectDir: projectDir,
                                                     templates: MotionRenderers.templatesDirectory,
                                                     backend: MotionRenderers.defaultBackend)
                let cached = FileManager.default.fileExists(atPath: projectDir.appendingPathComponent(piece.asset).path)
                out[c.id] = MotionStatus(stale: !cached, notes: piece.notes)
            } catch {
                out[c.id] = MotionStatus(stale: false, notes: [error.message])
            }
        }
        return out
    }
}

extension ProjectSession {
    /// Adds a photo/video cutaway at output time `time` (clipped to the program). Used by dragging from the media panel.
    /// Graphics lanes (`lane >= 0`) get 3 s; a video dropped on a video track (`lane < 0`) gets its own length.
    @discardableResult
    public func addCutaway(file: URL, at time: Double, lane: Int = 0, mediaIn: Double = 0, duration: Double? = nil,
                           name: String? = nil, expected: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        guard mediaIn.isFinite, mediaIn >= 0, duration.map({ $0.isFinite && $0 > 0 }) ?? true else {
            throw .user("Invalid in point or duration.")
        }
        guard time.isFinite else { throw .user("Invalid start time.") }
        let dir = directory
        let asset = try await io.run { () throws(PipelineError) in
            try CutawayEdit(paths: EditDayPaths()).importAsset(file, kind: nil, projectDir: dir)
        }
        var natural: Double?
        if asset.kind == "video" {
            let file = dir.appendingPathComponent(asset.relative)
            let length = try? await MediaProbe.probe(file).duration
            if let length, length > 0, mediaIn >= length { throw .user("The in point is past the end of the video (\(Format.number(length, 2)) s).") }
            if lane < 0 { natural = length }
        }
        return try await edit(command: "cutaway-add", expected: expected) { project, content throws(PipelineError) in
            let total = content.duration
            guard total > 0 else { throw .user("Import footage before adding cutaways.") }
            let rest = natural.map { $0 - mediaIn }.flatMap { $0 > 0.1 ? $0 : nil }
            let length = min(duration ?? rest ?? 3, total)
            let start = max(0, min(time, total - length)), end = start + length
            // Placed by its output range; the source anchors are only a fallback, so it may lie over a gap.
            let first = content.map.sourceTime(forOutput: start + 0.001)?.time ?? 0
            let last = content.map.sourceTime(forOutput: end - 0.001)?.time ?? first
            let id = CutawayEdit.nextID(project.cutaways)
            var c = Cutaway(id: id, start: .t(first), end: .t(max(first, last)), kind: CutawayKind(rawValue: asset.kind), asset: asset.relative)
            c.manualRange = start...end
            c.lane = lane
            c.mediaOffset = mediaIn
            c.name = name.flatMap(Cutaway.cleanName)
            project.cutaways.append(c)
            return "cutaway \(id): \(asset.kind) \(asset.relative) at \(String(format: "%.2f", start)) s"
        }
    }

    /// Adds a photo or video over spoken words, and stays on them through later cuts.
    @discardableResult
    public func addCutaway(file: URL, over range: ClosedRange<Int>, wordsDigest: String?, lane: Int = 0,
                           expected: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        let dir = directory
        let asset = try await io.run { () throws(PipelineError) in
            try CutawayEdit(paths: EditDayPaths()).importAsset(file, kind: nil, projectDir: dir)
        }
        return try await edit(command: "cutaway-add", expected: expected) { project, content throws(PipelineError) in
            guard content.wordsDigest == wordsDigest, content.transcript.indices.contains(range.lowerBound),
                  content.transcript.indices.contains(range.upperBound) else { throw Self.transcriptChanged }
            let kept = content.transcript[range].filter(\.kept).map(\.index)
            guard let first = kept.first, let last = kept.last else { throw .user("The selected words are cut. Restore them or select others.") }
            let id = CutawayEdit.nextID(project.cutaways)
            var c = Cutaway(id: id, start: .word(first), end: .word(last), kind: CutawayKind(rawValue: asset.kind), asset: asset.relative)
            c.lane = lane
            project.cutaways.append(c)
            return "cutaway \(id): \(asset.kind) \(asset.relative) over words \(first)–\(last)"
        }
    }
}
