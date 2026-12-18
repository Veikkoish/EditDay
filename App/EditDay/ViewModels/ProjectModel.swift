import EditDayCore
import EditDayPipeline
import Foundation
import Observation

enum BottomTab: String, CaseIterable, Identifiable, Sendable {
    case transcript = "Transcript", captions = "Captions"
    var id: String { rawValue }
}

enum InspectorTab: String, CaseIterable, Identifiable, Sendable {
    case selection = "Selection", activity = "Activity", usage = "Usage"
    var id: String { rawValue }
}

/// A caption card as the UI saw it when an edit began.
struct CaptionTarget: Sendable, Equatable {
    var card: Int
    var manualID: String? = nil
    var base: EditBase? = nil
    var wordsDigest: String?
    var start: Double
    var end: Double
}

/// An in-place transcript word edit, with the state it started on.
struct WordEdit: Equatable, Sendable {
    var index: Int
    var base: EditBase
    var wordsDigest: String?
}

/// View model of one open project: mirrors the `ProjectSession` and forwards edits to it.
@MainActor @Observable
final class ProjectModel {
    let session: ProjectSession
    let directory: URL
    let paths: EditDayPaths
    let playback = PlaybackController()
    let timeline = TimelineModel()

    private(set) var title = ""
    private(set) var version = 0
    /// The project state `content` belongs to; gestures capture it when they start.
    private(set) var base = EditBase(version: 0, digest: "")
    private(set) var content: SessionContent
    private(set) var historyState: HistoryState
    private(set) var activity: [ProjectStore.Activity] = []
    private(set) var captionRects: [NormalizedRect] = []
    private(set) var changedWords: Set<Int> = []
    private(set) var changedCards: Set<Int> = []
    private(set) var reloadError: String?
    private(set) var renderProgress: Double?
    let youtubePublish: PublishModel
    let instagramPublish: InstagramPublishModel
    let tiktokPublish: TikTokPublishModel
    var showExport = false
    private(set) var exportedFile: URL?
    private(set) var exportedPlatform: String?
    private(set) var exportedVersion: Int?
    private(set) var exportError: String?
    /// Drafts for the Publish tab; in memory only until publishing is built.
    var publishTitle = ""
    var publishDescription = ""
    var preparingSectionMattes = false
    var sectionMatteError: String?
    var sectionPreparationEnabled = false
    var sectionPreparationBase: EditBase?
    var pendingWordEdits = 0

    func setCaptionAppearance(size: Double? = nil, centerY: Double? = nil, font: String? = nil) {
        perform { session throws(PipelineError) in
            try await session.setCaptionAppearance(size: size, centerY: centerY, font: font)
        }
    }

    var workflowProgress: String?
    var statusLine: String?
    var errorMessage: String?

    let platforms: [Platform]
    var previewMode: PreviewMode = .reels
    var showSafeZones = false
    var bottomTab: BottomTab = .transcript
    var inspectorTab: InspectorTab = .activity
    var selection: ClosedRange<Int>? {
        didSet { if selection != nil { timeline.selected = nil } }
    }
    var editingWord: WordEdit?
    /// `CaptionItem.id` being edited in the captions list.
    var editingCaption: Int?

    @ObservationIgnored private var eventTask: Task<Void, Never>?
    @ObservationIgnored private var highlightTask: Task<Void, Never>?
    @ObservationIgnored private var boundsGeneration = 0

    static func open(_ directory: URL, paths: EditDayPaths, live: Bool) async throws(PipelineError) -> ProjectModel {
        let session = try await ProjectSession.open(directory, watch: live)
        // Subscribe before seeding the feed so no activity line is missed; duplicates are dropped on append.
        let events = live ? await session.events() : nil
        let model = ProjectModel(session: session, paths: paths, content: await session.content,
                                 history: await session.historyState)
        let state = await session.state()
        model.title = state.title
        model.version = state.base.version
        model.base = state.base
        model.content = state.content
        model.timeline.project = model
        model.timeline.contentChanged(state.content)
        model.activity = await session.activity
        model.sectionPreparationEnabled = live
        model.prepareSectionMattesIfNeeded()
        if let events {
            model.listen(to: events)
            model.playback.rebuild(session: session, debounce: false)
        }
        await model.refreshCaptionRects()
        return model
    }

    private init(session: ProjectSession, paths: EditDayPaths, content: SessionContent, history: HistoryState) {
        self.session = session
        youtubePublish = PublishModel(directory: session.directory, paths: paths)
        instagramPublish = InstagramPublishModel(directory: session.directory, paths: paths)
        tiktokPublish = TikTokPublishModel(directory: session.directory, paths: paths)
        self.directory = session.directory
        self.paths = paths
        self.content = content
        historyState = history
        platforms = (try? PlatformLoader.loadAll()) ?? []
    }

    func close() {
        eventTask?.cancel()
        highlightTask?.cancel()
        sectionPreparationEnabled = false
        playback.shutdown()
        timeline.close()
        let session = session
        Task { await session.close() }
    }

    // MARK: - Live sync

    private func listen(to events: AsyncStream<SessionEvent>) {
        eventTask = Task { [weak self] in
            for await event in events {
                guard let self else { return }
                await self.handle(event)
            }
        }
    }

    private func handle(_ event: SessionEvent) async {
        switch event {
        case .projectChanged, .contentChanged:
            reloadError = nil
            await sync()
        case .activityAppended(let entries):
            let fresh = entries.filter { entry in !activity.contains(entry) }
            activity += fresh
            historyState = await session.historyState
        case .reloadFailed(let error):
            reloadError = error.message
        }
    }

    /// Mirrors the session's current state (one actor hop, so `base` and `content` belong together).
    func sync() async {
        let state = await session.state()
        let old = content, new = state.content
        historyState = state.history
        title = state.title
        version = state.base.version
        base = state.base
        timeline.stateChanged(base: state.base, wordsDigest: new.wordsDigest)
        if let edit = editingWord, edit.wordsDigest != new.wordsDigest {
            editingWord = nil
            statusLine = "Transcript changed outside the app; word edit cancelled"
        }
        defer { prepareSectionMattesIfNeeded() }
        guard new != old else { return }
        content = new
        timeline.contentChanged(new)
        markChanges(from: old, to: new)
        if old.wordsDigest != new.wordsDigest { selection = nil }
        if old.captions != new.captions { editingCaption = nil }
        playback.rebuild(session: session)
        await refreshCaptionRects()
    }

    /// Runs a strict edit and mirrors its result before returning. False if it was refused.
    func commit(
        _ operation: @Sendable (ProjectSession) async throws(PipelineError) -> ProjectSnapshot
    ) async -> Bool {
        var ok = true
        do throws(PipelineError) {
            _ = try await operation(session)
        } catch {
            errorMessage = error.message
            ok = false
        }
        await sync()
        return ok
    }

    func reloadAfterMotionRender() async {
        await session.reloadContent()
        await sync()
        await timeline.loadMotionStatus()
    }

    // MARK: - Word text

    func beginWordEdit(_ index: Int) {
        guard editingWord == nil, content.transcript.indices.contains(index) else { return }
        playback.pause()
        editingWord = WordEdit(index: index, base: base, wordsDigest: content.wordsDigest)
    }

    /// Ends the edit of word `index`; `text` nil cancels. Only the first call per edit does anything.
    func endWordEdit(_ index: Int, text: String?) {
        guard let edit = editingWord, edit.index == index else { return }
        editingWord = nil
        guard let text, content.transcript.indices.contains(index) else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != content.transcript[index].text else { return }
        pendingWordEdits += 1
        Task {
            defer { pendingWordEdits -= 1 }
            do throws(PipelineError) { _ = try await session.setWordText(index, text: trimmed, wordsDigest: edit.wordsDigest, expected: edit.base) }
            catch { errorMessage = error.message }
        }
    }

    private func markChanges(from old: SessionContent, to new: SessionContent) {
        guard old.wordsDigest == new.wordsDigest else { return }
        var words = Set<Int>()
        for (a, b) in zip(old.transcript, new.transcript) where a.kept != b.kept || a.text != b.text {
            words.insert(b.index)
        }
        let oldText = Dictionary(old.captions.map { ($0.card, $0.text) }, uniquingKeysWith: { a, _ in a })
        let cards = Set(new.captions.filter { oldText[$0.card] != $0.text }.map(\.card))
        guard !words.isEmpty || !cards.isEmpty else { return }
        changedWords = words
        changedCards = cards
        highlightTask?.cancel()
        highlightTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            self?.changedWords = []
            self?.changedCards = []
        }
    }

    private func refreshCaptionRects() async {
        boundsGeneration += 1
        let mine = boundsGeneration
        let content = content
        let rects = await Task.detached { CaptionBounds.normalized(content: content) }.value
        if mine == boundsGeneration { captionRects = rects }
    }

    // MARK: - Derived

    func caption(at t: Double) -> CaptionItem? {
        content.captions.first { t >= $0.outputStart && t < $0.outputEnd }
    }

    var currentCaptionRect: NormalizedRect? {
        guard let c = caption(at: playback.time), captionRects.indices.contains(c.id) else { return nil }
        return captionRects[c.id]
    }

    var currentWord: Int? {
        guard playback.isPlaying || playback.time > 0 else { return nil }
        return content.wordIndex(atOutput: playback.time)
    }

    // MARK: - Edits

    func cutSelection() {
        guard let range = selection else { return }
        selection = nil
        let digest = content.wordsDigest
        perform { s throws(PipelineError) in try await s.removeWords(range, wordsDigest: digest) }
    }

    func restoreSelection() {
        guard let range = selection else { return }
        selection = nil
        restore(range)
    }

    func restore(_ range: ClosedRange<Int>) {
        let digest = content.wordsDigest
        perform { s throws(PipelineError) in try await s.restoreWords(range, wordsDigest: digest) }
    }

    /// What the UI is showing for grouped card `card` right now; the session refuses the edit if it changed.
    func captionTarget(_ item: CaptionItem) -> CaptionTarget? {
        let card = item.card
        guard content.timeline.captions.indices.contains(item.id) else { return nil }
        let resolved = content.timeline.captions[item.id]
        if resolved.isManual {
            return CaptionTarget(card: card, manualID: resolved.id, base: base, wordsDigest: content.wordsDigest,
                                 start: item.outputStart, end: item.outputEnd)
        }
        let cards = content.inputs.detailed.cards
        guard cards.indices.contains(card) else { return nil }
        return CaptionTarget(card: card, wordsDigest: content.wordsDigest, start: cards[card].start, end: cards[card].end)
    }

    func setCaption(_ target: CaptionTarget?, text: String?) {
        editingCaption = nil
        guard let target else {
            errorMessage = "the captions changed; nothing was changed, try again"
            return
        }
        if let id = target.manualID, let base = target.base, let text {
            timeline.commit { session throws(PipelineError) in
                try await session.setManualCaptionText(id: id, text: text, base: base)
            }
            return
        }
        perform { s throws(PipelineError) in
            try await s.setCaptionText(card: target.card, text: text, wordsDigest: target.wordsDigest,
                                       start: target.start, end: target.end)
        }
    }

    func editCurrentCaption() {
        guard let c = caption(at: playback.time) else { return }
        playback.pause()
        bottomTab = .captions
        editingCaption = c.id
    }

    func undo() { perform { s throws(PipelineError) in try await s.undo() } }
    func redo() { perform { s throws(PipelineError) in try await s.redo() } }

    func revert(before entry: ProjectStore.Activity) {
        let target = entry.version - 1
        guard target >= 0 else { return }
        perform { s throws(PipelineError) in try await s.revert(to: target) }
    }

    private func perform(
        _ operation: @escaping @Sendable (ProjectSession) async throws(PipelineError) -> ProjectSnapshot
    ) {
        let session = session
        Task {
            do throws(PipelineError) {
                _ = try await operation(session)
            } catch {
                errorMessage = error.message
            }
        }
    }

    func runLocalWorkflow(transcribe: Bool) {
        guard workflowProgress == nil else { return }
        let paths = paths, dir = directory, project = content.inputs.project, digest = content.wordsDigest
        workflowProgress = transcribe ? "Transcribing locally…" : "Planning rough cut…"
        Task {
            let failure = await Task.detached { () -> String? in
                do throws(PipelineError) {
                    if transcribe {
                        _ = try await Transcribe(paths: paths).run(projectDir: dir, initialProject: project)
                    } else {
                        _ = try await PlanRoughcut(paths: paths).run(
                            projectDir: dir, initialProject: project, wordsDigest: digest)
                    }
                    return nil
                } catch { return error.message }
            }.value
            _ = await session.reload()
            await sync()
            workflowProgress = nil
            if let failure { errorMessage = failure }
        }
    }

    // MARK: - Render

    func render(platform: String? = nil) {
        guard renderProgress == nil else { return }
        renderProgress = 0
        statusLine = nil
        exportedFile = nil
        exportError = nil
        let paths = paths, dir = directory, startVersion = version
        let folder = ExportFolder.path
        let progress: @Sendable (Double) -> Void = { [weak self] value in
            Task { @MainActor in
                guard let self, let current = self.renderProgress else { return }
                self.renderProgress = max(current, value)
            }
        }
        Task {
            let result: Result<RenderSummary, PipelineError> = await Task.detached {
                do throws(PipelineError) {
                    return .success(try await RenderProject(paths: paths).run(projectDir: dir, platform: platform, progress: progress))
                } catch {
                    return .failure(error)
                }
            }.value
            var failure: String?
            switch result {
            case .success(let summary):
                let rendered = URL(fileURLWithPath: summary.file, relativeTo: dir).absoluteURL
                do {
                    let file = try await Task.detached { try ExportFolder.add(rendered, to: folder) }.value
                    exportedFile = file
                    exportedPlatform = platform
                    exportedVersion = startVersion
                    statusLine = "Exported \(file.lastPathComponent)"
                } catch {
                    failure = "Rendered to \(rendered.path), but copying it to \(folder) failed: \(error.localizedDescription)"
                }
            case .failure(let error): failure = error.message
            }
            renderProgress = nil
            exportError = failure
            if let failure, !showExport { errorMessage = failure }
        }
    }
}
