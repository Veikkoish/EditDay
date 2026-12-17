import AppKit
import EditDayCore
import EditDayPipeline
import Foundation
import Observation

enum TimelineSelection: Equatable, Sendable {
    case cutaway(String)
    /// Grouped-card index (`CaptionItem.card`).
    case card(Int)
}

/// An in-progress drag. Only view state: nothing is written until it ends.
struct TimelineDrag: Equatable {
    enum Target: Equatable {
        case cutaway(id: String, handle: CutawayDrag.Handle)
        case cutEdge(entry: Int, edge: CutEdgeDrag.Edge)
    }

    var target: Target
    var base: EditBase
    var wordsDigest: String?
    /// Output range of the dragged block when the drag started.
    var original: ClosedRange<Double>
    var deltaSeconds: Double = 0
    var proposal: CutawayDrag.Proposal?
    var change: CutEdgeDrag.Change?
}

/// One cutaway as the lane draws it.
struct CutawayBlock: Identifiable, Equatable {
    var cutaway: Cutaway
    /// Where the anchors put it, ignoring other cutaways.
    var range: ClosedRange<Double>
    /// Where it is on screen; shorter than `range` when a later cutaway truncates it, nil when it is dropped.
    var shown: ClosedRange<Double>?
    var id: String { cutaway.id }
}

/// Timeline state of one project: viewport, selection, the running drag, commits and motion renders.
@MainActor @Observable
final class TimelineModel {
    @ObservationIgnored weak var project: ProjectModel?

    /// Nil = fit the whole output into the view.
    var viewport: TimelineViewport?
    var width: Double = 0
    var selected: TimelineSelection?
    private(set) var drag: TimelineDrag?
    private(set) var committing = false
    private(set) var rendering: Set<String> = []
    private(set) var motionStatus: [String: MotionStatus] = [:]

    private(set) var grid = WordGrid(words: [], map: TimelineMap(cuts: []), sourceId: "")
    private(set) var blocks: [CutawayBlock] = []

    /// The current mouse gesture was cancelled (Esc, external change); ignore it until the button is up.
    @ObservationIgnored private var deadGesture = false
    @ObservationIgnored private var renderTasks: [String: (token: UUID, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private var statusGeneration = 0

    var currentViewport: TimelineViewport {
        viewport ?? .fitting(duration: project?.content.duration ?? 0, width: max(width, 1))
    }

    func close() {
        for entry in renderTasks.values { entry.task.cancel() }
        renderTasks = [:]
    }

    // MARK: - Sync with the project

    func contentChanged(_ content: SessionContent) {
        let inputs = content.inputs
        let words = inputs.words?.words ?? []
        grid = WordGrid(words: words, map: content.map, sourceId: inputs.words?.source ?? content.sourceId)
        let shown = Dictionary(content.timeline.cutaways.map { ($0.id, $0.outputStart...max($0.outputStart, $0.outputEnd)) },
                               uniquingKeysWith: { a, _ in a })
        blocks = inputs.project.cutaways.compactMap { c in
            let solo = TimelineBuilder.soloOutputRange(of: c, project: inputs.project, words: inputs.words)
            guard let range = solo ?? shown[c.id] else { return nil }
            return CutawayBlock(cutaway: c, range: range, shown: shown[c.id])
        }
        switch selected {
        case .cutaway(let id) where !inputs.project.cutaways.contains { $0.id == id }: selected = nil
        case .card(let i) where !inputs.detailed.cards.indices.contains(i): selected = nil
        default: break
        }
        refreshMotionStatus(content)
    }

    func stateChanged(base: EditBase, wordsDigest: String?) {
        guard let drag, drag.base != base || drag.wordsDigest != wordsDigest else { return }
        self.drag = nil
        deadGesture = true
        project?.statusLine = "Project changed outside the app; drag cancelled"
    }

    private func refreshMotionStatus(_ content: SessionContent) {
        guard let dir = project?.directory else { return }
        statusGeneration += 1
        let mine = statusGeneration
        Task {
            let status = await Task.detached { ProjectSession.motionStatus(content: content, projectDir: dir) }.value
            if mine == statusGeneration { motionStatus = status }
        }
    }

    /// Snapshot mode renders once, so it waits for the status.
    func loadMotionStatus() async {
        guard let project else { return }
        let content = project.content, dir = project.directory
        statusGeneration += 1
        motionStatus = await Task.detached { ProjectSession.motionStatus(content: content, projectDir: dir) }.value
    }

    // MARK: - Selection

    func select(_ selection: TimelineSelection?) {
        NSApp?.keyWindow?.makeFirstResponder(nil)
        selected = selection
        guard selection != nil, let project else { return }
        project.selection = nil
        project.inspectorTab = .selection
    }

    // MARK: - Drags

    func dragChanged(_ target: TimelineDrag.Target, translation: Double) {
        guard !deadGesture, let project else { return }
        if drag == nil {
            guard !committing else { deadGesture = true; return }
            let original: ClosedRange<Double>
            switch target {
            case .cutaway(let id, _):
                guard let block = blocks.first(where: { $0.id == id }) else { return }
                original = block.range
                select(.cutaway(id))
            case .cutEdge(let entry, _):
                let entries = project.content.map.entries
                guard entries.indices.contains(entry) else { return }
                original = entries[entry].outputStart...entries[entry].outputEnd
            }
            drag = TimelineDrag(target: target, base: project.base, wordsDigest: project.content.wordsDigest,
                                original: original)
        }
        guard var d = drag, d.target == target else { return }
        d.deltaSeconds = translation / currentViewport.pixelsPerSecond
        let content = project.content
        switch target {
        case .cutaway(let id, let handle):
            let others = blocks.filter { $0.id != id }.map { $0.shown ?? $0.range }
            let start = d.original.lowerBound
            let before = others.filter { $0.lowerBound < start }.map(\.upperBound).max()
            let after = others.filter { $0.lowerBound > start }.map(\.lowerBound).min()
            var targets: [Double] = []
            if !NSEvent.modifierFlags.contains(.option) {
                targets = [project.playback.time] + others.flatMap { [$0.lowerBound, $0.upperBound] }
                    + content.map.entries.flatMap { [$0.outputStart, $0.outputEnd] }
            }
            d.proposal = CutawayDrag.propose(handle: handle, original: d.original, delta: d.deltaSeconds, grid: grid,
                                             before: before, after: after, snapTargets: targets,
                                             snapTolerance: 8 / currentViewport.pixelsPerSecond)
        case .cutEdge(let entry, let edge):
            d.change = CutEdgeDrag.propose(entry: entry, edge: edge, delta: d.deltaSeconds, map: content.map,
                                           words: content.inputs.words?.words ?? [],
                                           kept: content.transcript.map(\.kept), sourceId: content.sourceId)
        }
        drag = d
    }

    func dragEnded() {
        defer { deadGesture = false }
        guard let d = drag, let project else { drag = nil; return }
        drag = nil
        switch d.target {
        case .cutaway(let id, let handle):
            guard let p = d.proposal, abs(d.deltaSeconds) > 1e-6,
                  let c = blocks.first(where: { $0.id == id })?.cutaway, CutawayDrag.apply(p, to: c) != c else { return }
            let command = handle == .body ? "cutaway-move" : "cutaway-trim"
            let base = d.base
            commit(prepare: handle != .body && c.kind == .motion ? id : nil) { s throws(PipelineError) in
                try await s.setCutawayRange(id: id, proposal: p, command: command, expected: base)
            }
        case .cutEdge:
            guard let change = d.change else { return }
            let base = d.base, digest = d.wordsDigest
            project.selection = nil
            commit { s throws(PipelineError) in try await s.applyCutEdge(change, wordsDigest: digest, expected: base) }
        }
    }

    /// Esc. Returns false if no drag was running.
    func cancelDrag() -> Bool {
        guard drag != nil else { return false }
        drag = nil
        deadGesture = true
        return true
    }

    // MARK: - Commits

    /// Runs one strict edit. `prepare` names a motion cutaway to render into the cache once the edit has landed.
    func commit(prepare: String? = nil,
                _ operation: @escaping @Sendable (ProjectSession) async throws(PipelineError) -> ProjectSnapshot) {
        guard let project else { return }
        guard !committing else { project.statusLine = "Still saving the previous edit"; return }
        committing = true
        Task {
            let ok = await project.commit(operation)
            committing = false
            if ok, let prepare { render(id: prepare) }
        }
    }

    func deleteCutaway(_ id: String) {
        guard let base = project?.base else { return }
        commit { s throws(PipelineError) in try await s.removeCutaway(id: id, expected: base) }
    }

    func swap(_ id: String, file: URL, base: EditBase) {
        commit { s throws(PipelineError) in try await s.swapCutawayAsset(id: id, file: file, expected: base) }
    }

    func chooseSwapFile(_ id: String) {
        guard let base = project?.base else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image, .movie]
        panel.allowsMultipleSelection = false
        panel.prompt = "Swap"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        swap(id, file: url, base: base)
    }

    func setParams(_ id: String, _ params: JSONValue, base: EditBase) {
        let motion = blocks.first { $0.id == id }?.cutaway.kind == .motion
        commit(prepare: motion ? id : nil) { s throws(PipelineError) in
            try await s.setCutawayParams(id: id, params: params, expected: base)
        }
    }

    func splitAtPlayhead(card: Int) {
        guard let project else { return }
        let content = project.content
        guard let word = content.wordIndex(atOutput: project.playback.time),
              ProjectSession.canSplit(card: card, beforeWord: word, content: content) else {
            project.errorMessage = "Move the playhead onto a later word of this caption first (each half needs at least 0.25 s)."
            return
        }
        let base = project.base, digest = content.wordsDigest
        commit { s throws(PipelineError) in try await s.splitCaption(card: card, beforeWord: word, wordsDigest: digest, expected: base) }
    }

    func mergeWithNext(card: Int) {
        guard let project else { return }
        let base = project.base, digest = project.content.wordsDigest
        commit { s throws(PipelineError) in try await s.mergeCaption(card: card, wordsDigest: digest, expected: base) }
    }

    // MARK: - Motion renders

    /// Renders one motion piece into the cache (no history version). A newer call for the same id cancels this one.
    func render(id: String) {
        guard let project else { return }
        renderTasks[id]?.task.cancel()
        let token = UUID()
        let dir = project.directory
        rendering.insert(id)
        let task = Task { [weak self] in
            var failure: PipelineError?
            do throws(PipelineError) {
                _ = try await MotionPipeline().prepare(projectDir: dir, id: id)
            } catch {
                failure = error
            }
            guard let self, self.renderTasks[id]?.token == token else { return }
            self.renderTasks[id] = nil
            self.rendering.remove(id)
            if Task.isCancelled { return }
            if let failure {
                self.project?.errorMessage = failure.message
            } else {
                await self.project?.reloadAfterMotionRender()
            }
        }
        renderTasks[id] = (token, task)
    }

    // MARK: - Viewport

    func zoom(by factor: Double, around t: Double) {
        viewport = clamped(currentViewport.zoomed(by: factor, around: t))
    }

    func scroll(byPixels dx: Double) {
        var v = currentViewport
        v.origin += dx / v.pixelsPerSecond
        viewport = clamped(v)
    }

    private func clamped(_ v: TimelineViewport) -> TimelineViewport {
        var out = v
        out.origin = min(max(0, v.origin), max(0, v.duration - width / v.pixelsPerSecond))
        return out
    }
}
