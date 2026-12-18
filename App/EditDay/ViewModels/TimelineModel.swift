import AppKit
import EditDayCore
import EditDayPipeline
import Foundation
import Observation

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
    /// Every selected item across all lanes; the logic lives in Core.
    var selection = TimelineSelection()
    /// The primary selection, which the inspector and single-item verbs act on. Setting it replaces the selection.
    var selected: PrecisionTarget? {
        get { selection.primary }
        set { selection.select(newValue) }
    }
    var pictureIDs: Set<String> { selection.pictureIDs }
    var snap = true
    /// The audio mixer popover, opened from the toolbar or by clicking an imported audio row.
    var showMixer = false
    var drag: TimelineDrag?
    private(set) var committing = false
    private(set) var rendering: Set<String> = []
    private(set) var motionStatus: [String: MotionStatus] = [:]

    private(set) var grid = WordGrid(words: [], map: TimelineMap(cuts: []), sourceId: "")
    private(set) var blocks: [CutawayBlock] = []

    /// The current mouse gesture was cancelled (Esc, external change); ignore it until the button is up.
    @ObservationIgnored var deadGesture = false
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
        var alive = Set(content.map.entries.map { PrecisionTarget.picture($0.cutID) })
        alive.formUnion(blocks.map { .graphic($0.id) })
        alive.formUnion(content.timeline.captions.map { .caption($0.id) })
        selection = selection.surviving(ids: alive)
        if var v = viewport {
            v.duration = content.duration
            viewport = v.pixelsPerSecond * v.duration <= width ? nil : clampedViewport(v)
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

    func select(_ target: PrecisionTarget?) {
        NSApp?.keyWindow?.makeFirstResponder(nil)
        selected = target
        revealInInspector()
    }

    /// ⌘-click: add or remove one item of any lane.
    func toggle(_ target: PrecisionTarget) {
        NSApp?.keyWindow?.makeFirstResponder(nil)
        selection.toggle(target)
        revealInInspector()
    }

    /// A click on a clip: ⌘ toggles it, ⇧ extends within the lane, otherwise it becomes the only selection.
    func click(_ target: PrecisionTarget) {
        let flags = NSEvent.modifierFlags
        if flags.contains(.command) { toggle(target) } else if flags.contains(.shift) { extend(to: target) } else { select(target) }
    }

    func revealInInspector() {
        guard !selection.isEmpty, let project else { return }
        project.selection = nil
        project.inspectorTab = .selection
    }

    // MARK: - Drags

    /// Esc. Returns false if no drag was running.
    func cancelDrag() -> Bool {
        guard drag != nil else { return false }
        drag = nil
        deadGesture = true
        return true
    }

    // MARK: - Commits

    /// Runs one strict edit. `prepare` names a motion cutaway to render into the cache once the edit has landed.
    func commit(prepare: String? = nil, after: (() -> Void)? = nil,
                _ operation: @escaping @Sendable (ProjectSession) async throws(PipelineError) -> ProjectSnapshot) {
        guard let project else { return }
        guard !committing else { project.statusLine = "Still saving the previous edit"; return }
        committing = true
        Task {
            let ok = await project.commit(operation)
            committing = false
            if ok { after?() }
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

    func addCutaway(file: URL, at time: Double) {
        guard let base = project?.base else { return }
        commit { s throws(PipelineError) in try await s.addCutaway(file: file, at: time, expected: base) }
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
        let v = currentViewport.zoomed(by: factor, around: t)
        viewport = v.pixelsPerSecond * v.duration <= width ? nil : clampedViewport(v)
    }

    func scroll(byPixels dx: Double) {
        guard var v = viewport else { return }
        v.origin += dx / v.pixelsPerSecond
        viewport = clampedViewport(v)
    }

    func clampedViewport(_ v: TimelineViewport) -> TimelineViewport {
        var out = v
        out.origin = min(max(0, v.origin), max(0, v.duration - width / v.pixelsPerSecond))
        return out
    }
}
