import EditDayCore
import EditDayPipeline
import Foundation
import Observation

enum BottomTab: String, CaseIterable, Identifiable, Sendable {
    case transcript = "Transcript", captions = "Captions", media = "Media", audio = "Audio", text = "Titles", review = "Review", images = "Images"
    var id: String { rawValue }
}

/// A caption card as the UI saw it when an edit began.
struct CaptionTarget: Sendable, Equatable {
    struct Translation: Sendable, Equatable {
        var language: SpeechLanguage
        var unit: Int
    }

    /// Set when a translation of the caption is edited, not the caption.
    var translation: Translation? = nil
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
    /// Voice-over recording; lives here so a take survives switching tabs.
    let voice = VoiceRecording()
    let timeline = TimelineModel()
    let styles = StylesModel()
    var previewProxyBusy = false
    @ObservationIgnored var previewProxyTask: Task<Void, Never>?

    private(set) var title = ""
    private(set) var version = 0
    /// The project state `content` belongs to; gestures capture it when they start.
    private(set) var base = EditBase(version: 0, digest: "")
    private(set) var content: SessionContent
    /// What `EditorSuggestions` finds in `content`.
    private(set) var suggestions: [EditorSuggestion] = []
    @ObservationIgnored var answeringSuggestion = false
    private(set) var historyState: HistoryState
    private(set) var activity: [ProjectStore.Activity] = []
    private(set) var captionRects: [NormalizedRect] = []
    private(set) var captionViolations: [Platform.ID: [CaptionItem]] = [:]
    private(set) var captionBoundsReady = false
    private(set) var changedWords: Set<Int> = []
    private(set) var changedCards: Set<Int> = []
    private(set) var reloadError: String?
    private(set) var renderProgress: Double?
    private var renderRunID = UUID()
    /// The version being exported; moves on with changes that do not show in the video.
    @ObservationIgnored private var renderingVersion = 0
    private var renderTask: Task<Result<RenderSummary, PipelineError>, Never>?
    private(set) var renderCancelling = false
    var canCancelRender: Bool { renderTask != nil && !renderCancelling }

    func cancelRender() {
        guard renderTask != nil else { return }
        renderCancelling = true
        renderTask?.cancel()
    }
    let youtubePublish: PublishModel
    let instagramPublish: InstagramPublishModel
    let tiktokPublish: TikTokPublishModel
    var showExport = false
    private(set) var exportedFile: URL?
    private(set) var exportedPlatform: String?
    private(set) var exportedVersion: Int?
    private(set) var exportedTrackSignature: String?
    private(set) var exportedOptions: ExportOptions?
    private(set) var exportError: String?
    /// Drafts for the Publish tab; in memory only until publishing is built.
    var publishTitle = ""
    var publishDescription = ""
    var preparingSectionMattes = false
    var sectionMatteError: String?
    var sectionPreparationEnabled = false
    var sectionPreparationBase: EditBase?
    @ObservationIgnored var sectionPreparation: Task<Void, Never>?
    var pendingWordEdits = 0
    /// A caption style edit is in flight (the style controls ignore clicks meanwhile).
    var captionStyleBusy = false

    var workflowProgress: String?
    /// Heavy work in this project, shown in the top bar.
    let work = WorkTracker()
    /// The part of an export before its first frame (graphics, cutouts).
    private(set) var renderWork: String?
    var statusLine: String?
    var errorMessage: String?

    /// The apps that show a video of this shape full screen: none unless it is 9:16.
    var platforms: [Platform] { content.inputs.zones.platforms }
    var previewMode: PreviewMode = .reels
    var showSafeZones = false
    /// Choosing a tab, from anywhere, also opens its panel.
    var bottomTab: BottomTab = .transcript { didSet { panels.show(.text) } }
    /// Tab of the second left panel (Media / Audio).
    var mediaTab: BottomTab = .media { didSet { panels.show(.sources) } }
    var panels = PanelsModel.shared
    let color = ColorModel()
    let stabilizer = StabilizeModel()
    let voiceEnhancer = VoiceModel()
    let framing = FramingModel()
    let textCards = TextCardModel()
    let blender = BlenderPanelModel()
    let agents: AgentTabs
    /// Lives here so results survive switching tabs.
    var images: ImageSearch
    var selection: ClosedRange<Int>? {
        didSet { if selection != nil { timeline.selected = nil } }
    }
    var editingWord: WordEdit?
    /// `CaptionItem.id` being edited in the captions list.
    var editingCaption: Int? { didSet { if editingCaption != nil { captionStyleOpen = false } } }
    /// Text > Captions shows the look of the captions instead of their words.
    var captionStyleOpen = false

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
        model.suggestions = EditorSuggestions.list(state.content)
        model.previewMode = PreviewMode(rawValue: UserDefaults.standard.string(forKey: "defaultPreviewMode") ?? "reels") ?? .reels
        model.timeline.project = model
        model.styles.project = model
        model.color.attach(to: model)
        model.stabilizer.project = model
        model.voiceEnhancer.project = model
        model.framing.project = model
        model.textCards.project = model
        model.agents.project = model
        model.playback.installed = { [weak model] in
            model?.color.previewReplaced()
            model?.stabilizer.previewReplaced()
            model?.textCards.previewReplaced()
        }
        model.timeline.contentChanged(state.content)
        model.activity = await session.activity
        model.sectionPreparationEnabled = live
        model.prepareSectionMattesIfNeeded()
        model.stabilizer.measureMissing()
        model.voiceEnhancer.makeMissing()
        model.framing.measureMissing()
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
        images = ImageSearch(projectDir: session.directory, paths: paths)
        self.directory = session.directory
        self.paths = paths
        agents = AgentTabs(directory: session.directory, paths: paths)
        self.content = content
        historyState = history
    }

    func close() {
        previewProxyTask?.cancel()
        eventTask?.cancel()
        highlightTask?.cancel()
        sectionPreparationEnabled = false
        sectionPreparation?.cancel()
        playback.shutdown()
        timeline.close()
        color.close()
        stabilizer.close()
        voiceEnhancer.close()
        framing.close()
        textCards.close()
        agents.close()
        images.close()
        blender.cancelFrame()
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
            reloadError = error.message + (error.isDamagedProject ? ". Click the project in the library to restore it." : "")
        }
    }

    /// Mirrors the session's current state (one actor hop, so `base` and `content` belong together).
    /// Before the project folder moves: a late draft save would recreate the old folder.
    func finishDraftSaves() async {
        await youtubePublish.finishDraftSaves()
        await instagramPublish.finishDraftSaves()
        await tiktokPublish.finishDraftSaves()
        await agents.finishSaves()
    }

    func sync() async {
        let state = await session.state()
        let old = content, new = state.content, oldVersion = version
        historyState = state.history
        title = state.title
        version = state.base.version
        base = state.base
        timeline.stateChanged(base: state.base, wordsDigest: new.wordsDigest)
        if let edit = editingWord, edit.wordsDigest != new.wordsDigest {
            editingWord = nil
            statusLine = "Transcript changed outside the app; word edit cancelled"
        }
        defer {
            prepareSectionMattesIfNeeded()
            stabilizer.measureMissing()
            voiceEnhancer.makeMissing()
            framing.measureMissing()
        }
        guard new != old else { return }
        content = new
        suggestions = EditorSuggestions.list(new)
        if new.differsOnlyInSuggestions(from: old) {
            if exportedVersion == oldVersion { exportedVersion = version }  // still the same video
            if renderingVersion == oldVersion { renderingVersion = version }
            return playback.releasePlayhead()
        }
        timeline.contentChanged(new)
        textCards.contentChanged()
        color.contentChanged()
        if new.differsOnlyInCover(from: old) { return playback.releasePlayhead() }
        // New colours are drawn into the running preview; nothing else about the edit moved.
        if new.differsOnlyInGrades(from: old) {
            color.gradesChanged()
            return playback.releasePlayhead()
        }
        markChanges(from: old, to: new)
        if old.wordsDigest != new.wordsDigest { selection = nil }
        if let id = editingCaption,
           old.captions.first(where: { $0.id == id }) != new.captions.first(where: { $0.id == id }) {
            editingCaption = nil
            statusLine = "The caption changed; its draft was cancelled."
        }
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
        captionRects = []
        captionViolations = [:]
        captionBoundsReady = false
        let rects = await Task.detached { CaptionBounds.normalized(content: content) }.value
        guard mine == boundsGeneration else { return }
        captionRects = rects
        for platform in platforms {
            captionViolations[platform.id] = CaptionSafeZoneNavigation.violations(
                captions: content.shownCaptions, bounds: rects, platform: platform)
        }
        captionBoundsReady = rects.count == content.captions.count
    }

    // MARK: - Render

    func render(platform: String? = nil, options: ExportOptions = ExportOptions()) {
        guard renderProgress == nil else { return }
        renderProgress = 0
        renderCancelling = false
        let runID = UUID()
        renderRunID = runID
        statusLine = nil
        exportedFile = nil
        exportError = nil
        let paths = paths, dir = directory
        renderingVersion = version
        let folder = ExportFolder.path
        let progress: @Sendable (Double) -> Void = { [weak self] value in
            Task { @MainActor in
                guard let self, self.renderRunID == runID, !self.renderCancelling, let current = self.renderProgress else { return }
                self.renderProgress = max(current, value)
                if value > 0, let job = self.renderWork { self.work.end(job); self.renderWork = nil }
            }
        }
        let job = work.begin("Preparing export") { [weak self] in self?.cancelRender() }
        renderWork = job
        let step = work.stepReporter(job)
        let worker = Task.detached { () -> Result<RenderSummary, PipelineError> in
                do throws(PipelineError) {
                    let summary = try await RenderProject(paths: paths).run(
                        projectDir: dir, platform: platform, captions: options.captions, subtitles: options.subtitles, size: options.size,
                        progress: progress, preparing: { step($0, $1) })
                    return .success(summary)
                } catch {
                    return .failure(error)
                }
        }
        renderTask = worker
        Task {
            let result = await worker.value
            renderTask = nil
            work.end(job)
            renderWork = nil
            var failure: String?
            switch result {
            case .success(let summary):
                let rendered = URL(fileURLWithPath: summary.file, relativeTo: dir).absoluteURL
                let subtitles = summary.subtitles.map { URL(fileURLWithPath: $0, relativeTo: dir).absoluteURL }
                let cover = summary.cover.map { URL(fileURLWithPath: $0, relativeTo: dir).absoluteURL }
                do {
                    let file = try await Task.detached { try ExportFolder.add(rendered, subtitles: subtitles, cover: cover, to: folder) }.value
                    exportedFile = file
                    exportedPlatform = platform
                    exportedVersion = renderingVersion
                    exportedOptions = options
                    exportedTrackSignature = summary.trackSignature ?? ""
                    statusLine = Self.exported(file)
                } catch {
                    failure = "Rendered to \(rendered.path), but copying it to \(folder) failed: \(error.localizedDescription)"
                }
            case .failure(let error):
                if renderCancelling { statusLine = "Export cancelled" }
                else { failure = error.message }
            }
            renderProgress = nil
            renderCancelling = false
            exportError = failure
            if let failure, !showExport { errorMessage = failure }
        }
    }
}
