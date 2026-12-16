import EditDayCore
import EditDayPipeline
import Foundation
import Observation

enum BottomTab: String, CaseIterable, Identifiable, Sendable {
    case transcript = "Transcript", captions = "Captions"
    var id: String { rawValue }
}

enum InspectorTab: String, CaseIterable, Identifiable, Sendable {
    case activity = "Activity", usage = "Usage"
    var id: String { rawValue }
}

/// A caption card as the UI saw it when an edit began.
struct CaptionTarget: Sendable, Equatable {
    var card: Int
    var wordsDigest: String?
    var start: Double
    var end: Double
}

/// View model of one open project: mirrors the `ProjectSession` and forwards edits to it.
@MainActor @Observable
final class ProjectModel {
    let session: ProjectSession
    let directory: URL
    let paths: EditDayPaths
    let playback = PlaybackController()

    private(set) var title = ""
    private(set) var version = 0
    private(set) var content: SessionContent
    private(set) var historyState: HistoryState
    private(set) var activity: [ProjectStore.Activity] = []
    private(set) var captionRects: [NormalizedRect] = []
    private(set) var changedWords: Set<Int> = []
    private(set) var changedCards: Set<Int> = []
    private(set) var reloadError: String?
    private(set) var renderProgress: Double?
    private(set) var statusLine: String?
    var errorMessage: String?

    let platforms: [Platform]
    var previewMode: PreviewMode = .tiktok
    var showSafeZones = false
    var bottomTab: BottomTab = .transcript
    var inspectorTab: InspectorTab = .activity
    var selection: ClosedRange<Int>?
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
        let snapshot = await session.snapshot
        model.title = snapshot.project.title
        model.version = snapshot.version
        model.activity = await session.activity
        if let events {
            model.listen(to: events)
            model.playback.rebuild(session: session, debounce: false)
        }
        await model.refreshCaptionRects()
        return model
    }

    private init(session: ProjectSession, paths: EditDayPaths, content: SessionContent, history: HistoryState) {
        self.session = session
        self.directory = session.directory
        self.paths = paths
        self.content = content
        historyState = history
        platforms = (try? PlatformLoader.loadAll()) ?? []
    }

    func close() {
        eventTask?.cancel()
        highlightTask?.cancel()
        playback.shutdown()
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
            let old = content
            let snapshot = await session.snapshot
            let new = await session.content
            historyState = await session.historyState
            title = snapshot.project.title
            version = snapshot.version
            guard new != old else { return }
            content = new
            markChanges(from: old, to: new)
            if old.wordsDigest != new.wordsDigest { selection = nil }
            if old.captions != new.captions { editingCaption = nil }
            playback.rebuild(session: session)
            await refreshCaptionRects()
        case .activityAppended(let entries):
            let fresh = entries.filter { entry in !activity.contains(entry) }
            activity += fresh
            historyState = await session.historyState
        case .reloadFailed(let error):
            reloadError = error.message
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
    func captionTarget(card: Int) -> CaptionTarget? {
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

    // MARK: - Render

    func render() {
        guard renderProgress == nil else { return }
        renderProgress = 0
        statusLine = nil
        let paths = paths, dir = directory
        let progress: @Sendable (Double) -> Void = { [weak self] value in
            Task { @MainActor in
                guard let self, let current = self.renderProgress else { return }
                self.renderProgress = max(current, value)
            }
        }
        Task {
            let result: Result<RenderSummary, PipelineError> = await Task.detached {
                do throws(PipelineError) {
                    return .success(try await RenderProject(paths: paths).run(projectDir: dir, progress: progress))
                } catch {
                    return .failure(error)
                }
            }.value
            renderProgress = nil
            switch result {
            case .success(let summary): statusLine = "Rendered \(summary.file)"
            case .failure(let error): errorMessage = error.message
            }
        }
    }
}
