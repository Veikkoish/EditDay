import AppKit
import EditDayCore
import EditDayPipeline
import Foundation
import Observation
import UniformTypeIdentifiers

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
    var rowStride: Double = 33
    /// Rubber-band selection in lane-stack coordinates (nil when not dragging).
    var marqueeRect: CGRect?
    var marqueeState: MarqueeState?
    @ObservationIgnored var marqueeScrollTask: Task<Void, Never>?
    @ObservationIgnored var marqueePointer: CGPoint?
    /// The mouse over the lane stack, for H.
    @ObservationIgnored var pointer: CGPoint?
    /// Every selected item across all lanes; the logic lives in Core.
    var selection = TimelineSelection()
    /// The primary selection, which the inspector and single-item verbs act on. Setting it replaces the selection.
    var selected: PrecisionTarget? {
        get { selection.primary }
        set { selection.select(newValue); selectedKeyframe = nil }
    }
    /// The keyframe diamond last clicked on the timeline; ⌫ removes it. Cleared when the clip selection changes.
    var selectedKeyframe: KeyframeRef?
    /// The mark whose settings are open in the inspector (`PictureEditor` owns it; `eday here` reports it).
    var openMark: EditorUIState.Mark?
    var pictureIDs: Set<String> { selection.pictureIDs }
    var audioDurations: [UUID: Double] = [:]
    /// The audio clip being dragged, so its row draws above the others.
    var draggedAudio: UUID?
    var snap = true
    /// Deleting or trimming a V1 clip pulls everything later along. Off: a trim leaves a gap. Remembered between launches.
    var pullsLater = UserDefaults.standard.object(forKey: "timelinePullsLater") as? Bool ?? true {
        didSet { UserDefaults.standard.set(pullsLater, forKey: "timelinePullsLater") }
    }
    /// Show keyframe diamonds on every clip, not only the selected one. Remembered between launches.
    var showAllKeyframes = UserDefaults.standard.object(forKey: "showAllKeyframes") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showAllKeyframes, forKey: "showAllKeyframes") }
    }
    var drag: TimelineDrag?
    /// Extra video tracks (V2, V3, …) the user added with "+" before any clip is on them.
    var trackState = EditorTrackState()
    private var loadedTrackState = false
    /// Track deletions of this session, so undo also brings back the track and its lock/hide/mute settings.
    @ObservationIgnored var trackDeletions: [TrackDeletion] = []
    var addedVideoTracks: Int {
        get { trackState.addedVideoTracks }
        set { trackState.addedVideoTracks = newValue; saveTrackState() }
    }
    private(set) var committing = false
    /// Clips whose reversed footage is being made.
    var reversing = false
    /// Sound is being taken out of a clip or file.
    var extractingAudio = false
    /// The open "Extract One Sound…" sheet.
    var extractRequest: AudioExtractRequest?
    private(set) var rendering: Set<String> = []
    private(set) var motionStatus: [String: MotionStatus] = [:]

    private(set) var grid = WordGrid(words: [], map: TimelineMap(cuts: []), sourceId: "")
    private(set) var blocks: [CutawayBlock] = []

    /// The current mouse gesture was cancelled (Esc, external change); ignore it until the button is up.
    @ObservationIgnored var deadGesture = false
    @ObservationIgnored private var renderTasks: [String: (token: UUID, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private var statusGeneration = 0

    var currentViewport: TimelineViewport {
        viewport ?? .fitting(duration: project?.content.duration ?? 0, width: max(width * 0.85, 1))
    }

    func close() {
        for entry in renderTasks.values { entry.task.cancel() }
        renderTasks = [:]
    }

    // MARK: - Sync with the project

    func contentChanged(_ content: SessionContent) {
        let inputs = content.inputs
        if !loadedTrackState, let directory = project?.directory {
            trackState = EditorTrackState.load(directory: directory)
            loadedTrackState = true
        }
        followTrackHistory(inputs.project.cutaways)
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
        alive.formUnion((inputs.project.audioMix?.tracks ?? []).map { .audio($0.id) })
        selection = selection.surviving(ids: alive)
        if var v = viewport {
            v.duration = content.duration
            viewport = clampedViewport(v)
        }
        refreshMotionStatus(content)
    }

    func stateChanged(base: EditBase, wordsDigest: String?) {
        guard let drag, drag.base != base || drag.wordsDigest != wordsDigest else { return }
        self.drag = nil
        deadGesture = true
        project?.playback.endTrim()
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
        selectedKeyframe = nil
        let flags = NSEvent.modifierFlags
        if flags.contains(.command) { toggle(target) } else if flags.contains(.shift) { extend(to: target) } else { select(target) }
    }

    func revealInInspector() {
        guard !selection.isEmpty, let project else { return }
        project.selection = nil
    }

    // MARK: - Drags

    /// Esc. Returns false if no drag was running.
    func cancelDrag() -> Bool {
        guard drag != nil else { return false }
        drag = nil
        deadGesture = true
        project?.playback.endTrim()
        return true
    }

    // MARK: - Commits

    /// Runs one strict edit. `prepare` names a motion cutaway to render into the cache once the edit has landed.
    /// `finished` is always called, with whether it was saved.
    func commit(prepare: String? = nil, after: (() -> Void)? = nil, finished: ((Bool) -> Void)? = nil,
                _ operation: @escaping @Sendable (ProjectSession) async throws(PipelineError) -> ProjectSnapshot) {
        guard let project else { finished?(false); return }
        guard !committing else { project.statusLine = "Still saving the previous edit"; finished?(false); return }
        committing = true
        Task {
            let ok = await project.commit(operation)
            committing = false
            if ok { after?() } else { project.playback.endTrim() }
            finished?(ok)
            if ok, let prepare { render(id: prepare) }
        }
    }

    func deleteCutaway(_ id: String) {
        guard let base = project?.base else { return }
        commit { s throws(PipelineError) in try await s.removeCutaway(id: id, expected: base) }
    }

    /// An empty name goes back to the text, template or file name.
    func rename(_ id: String, to text: String, base: EditBase) {
        commit { s throws(PipelineError) in try await s.renameOverlay(id: id, name: text, expected: base) }
    }

    func swap(_ id: String, file: URL, base: EditBase) {
        commit { s throws(PipelineError) in try await s.swapCutawayAsset(id: id, file: file, expected: base) }
    }

    func addCutaway(file: URL, at time: Double, lane: Int = 0) {
        guard !trackState.locked.contains(lane), let base = project?.base else { return }
        commit { s throws(PipelineError) in try await s.addCutaway(file: file, at: time, lane: lane, expected: base) }
    }

    /// Video tracks above V1: those holding clips, or added with "+".
    var extraVideoTracks: Int {
        let used = (project?.content.inputs.project.cutaways.map { -$0.lane }.max() ?? 0)
        return min(Cutaway.maxVideoTracks, max(addedVideoTracks, used, 0))
    }

    /// Cutaway lanes top to bottom: G2, G1, then V(n)…V2 (V1 is the picture lane below them).
    var cutawayLanes: [Int] { [1, 0].filter(showsGraphics) + (extraVideoTracks > 0 ? Array((-extraVideoTracks)...(-1)) : []) }

    /// A video dropped on a graphics lane (or anywhere off the lanes) goes to the first video track instead,
    /// which is created if needed. Photos keep the lane they were dropped on.
    func addDropped(_ file: URL, at time: Double, lane: Int) {
        if ImportFiles.kind(of: file) == .audio { return addAudio(file, at: time) }
        let isVideo = UTType(filenameExtension: file.pathExtension)?.conforms(to: .movie) == true
        var target = lane
        if isVideo, lane >= 0 { target = -1 }
        if target < 0 { addedVideoTracks = max(addedVideoTracks, -target) }
        addCutaway(file: file, at: time, lane: target)
    }

    /// Audio dropped on any lane becomes an audio track starting at the drop time.
    private func addAudio(_ file: URL, at time: Double) {
        guard let base = project?.base else { return }
        commit { s throws(PipelineError) in
            try await s.importAudio(file: file, referenceSource: nil, expected: base, startOffset: time)
        }
    }

    func insertPicture(_ file: URL, at time: Double) {
        if ImportFiles.kind(of: file) == .audio { return addAudio(file, at: time) }
        guard let base = project?.base else { return }
        commit { s throws(PipelineError) in try await s.insertPicture(file: file, at: time, expected: base) }
    }

    func saveTrackState() {
        guard let project else { return }
        do { try trackState.save(directory: project.directory) }
        catch { project.errorMessage = "Could not save track settings: \(error.localizedDescription)" }
    }

    func toggleTrackLock(_ lane: Int, keepSelection: Bool = false) {
        if !trackState.locked.insert(lane).inserted { trackState.locked.remove(lane) }
        if !keepSelection { selection.clear() }
        saveTrackState()
    }

    func toggleTrackHidden(_ lane: Int) {
        if !trackState.hidden.insert(lane).inserted { trackState.hidden.remove(lane) }
        saveTrackState()
        Task { await project?.session.reloadContent() }
    }

    func toggleTrackMuted(_ lane: Int) {
        if !trackState.muted.insert(lane).inserted { trackState.muted.remove(lane) }
        saveTrackState()
        Task { await project?.session.reloadContent() }
    }

    func isLocked(_ target: PrecisionTarget) -> Bool {
        if case .graphic(let id) = target { return trackState.locked.contains(lane(id)) }
        return false
    }

    func addVideoTrack() { addedVideoTracks = min(Cutaway.maxVideoTracks, extraVideoTracks + 1) }

    static func laneName(_ lane: Int) -> String { Cutaway.laneName(lane) }

    /// Adds a text card at the playhead (one strict edit), selects it so the Inspector opens its motion editor and
    /// renders it into the cache.
    func addText(_ preset: TextCardPreset, text: String) {
        guard let project else { return }
        let base = project.base, time = project.playback.time
        commit(after: { [weak self] in
            guard let self, let id = project.content.inputs.project.cutaways.last?.id else { return }
            self.select(.graphic(id))
            self.render(id: id)
        }) { s throws(PipelineError) in
            try await s.addTextCard(preset, text: text, at: time, expected: base).snapshot
        }
    }

    /// Adds an animated graphic at the playhead, selects it and renders it.
    func addGraphic(_ starter: GraphicStarter) {
        guard let project else { return }
        let base = project.base, time = project.playback.time
        commit(after: { [weak self] in
            guard let self, let id = project.content.inputs.project.cutaways.last?.id else { return }
            self.select(.graphic(id))
            self.render(id: id)
        }) { s throws(PipelineError) in try await s.addGraphic(starter, at: time, expected: base).snapshot }
    }

    /// Gives every other graphic the colors of this one, as one undo step, and renders those that changed.
    func useLook(of id: String) {
        guard let project, !committing else { return }
        let base = project.base, locked = trackState.locked
        let before = Dictionary(project.content.inputs.project.cutaways.map { ($0.id, $0.params) }) { a, _ in a }
        commit(after: { [weak self] in
            let changed = project.content.inputs.project.cutaways.filter { before[$0.id] != $0.params }.map(\.id)
            project.statusLine = "\(counted(changed.count, "graphic")) recolored. ⌘Z undoes it."
            self?.render(ids: changed)
        }) { s throws(PipelineError) in try await s.useLook(of: id, locked: locked, expected: base).snapshot }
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

    func setParams(_ id: String, _ params: JSONValue, base: EditBase, finished: ((Bool) -> Void)? = nil) {
        let motion = blocks.first { $0.id == id }?.cutaway.kind == .motion
        commit(prepare: motion ? id : nil, finished: finished) { s throws(PipelineError) in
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
        let job = project.work.begin("Rendering graphic", fraction: 0) { [weak self] in self?.renderTasks[id]?.task.cancel() }
        let report = project.work.reporter(job)
        let task = Task { [weak self, work = project.work] in
            defer { work.end(job) }
            var failure: PipelineError?
            do throws(PipelineError) {
                _ = try await MotionPipeline().prepare(projectDir: dir, id: id, progress: report)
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

    /// One after another: each render uses most of the computer.
    func render(ids: [String]) {
        Task {
            for id in ids {
                render(id: id)
                await renderTasks[id]?.task.value
            }
        }
    }

    // MARK: - Viewport

    func zoom(by factor: Double, around t: Double) {
        let v = currentViewport.zoomed(by: factor, around: t)
        viewport = normalizedViewport(v)
    }

    func scroll(byPixels dx: Double) {
        var v = currentViewport
        v.origin += dx / v.pixelsPerSecond
        viewport = normalizedViewport(v)
    }

    /// The view can scroll past the last clip, up to where the end sits 10 % in from the left edge, so there is
    /// always empty timeline to the right (export still stops at the last element).
    func clampedViewport(_ v: TimelineViewport) -> TimelineViewport {
        var out = v
        let span = width / v.pixelsPerSecond
        out.origin = min(max(0, v.origin), max(0, v.duration - span * 0.1))
        return out
    }

    /// nil (fit the whole video) only while nothing is scrolled or zoomed in.
    func normalizedViewport(_ v: TimelineViewport) -> TimelineViewport? {
        let c = clampedViewport(v)
        return c.pixelsPerSecond * c.duration <= width && c.origin <= 1e-9 ? nil : c
    }
}

private extension Double { var nonZero: Double? { self == 0 ? nil : self } }

/// A keyframe on the timeline: its clip, which curve it belongs to, and its output time.
struct KeyframeRef: Equatable {
    enum Kind { case zoom, overlay, camera }
    let kind: Kind
    let clipID: String
    let time: Double
}
