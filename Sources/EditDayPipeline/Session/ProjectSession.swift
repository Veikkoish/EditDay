import EditDayCore
import Foundation

/// The app's live handle on one project folder.
///
/// - Holds the current `snapshot`, derived `content`, `activity` (whole log, oldest first) and `historyState`.
/// - Watches `project.json`, `derived/activity.jsonl`, `derived/` and the project folder (vnode sources that
///   re-arm after atomic renames/deletes); changes are debounced (~40 ms), deduplicated by digest and published
///   on every `events()` stream. The session's own writes are published the same way.
/// - All file I/O runs on a private serial queue (`SessionIO`), never on the cooperative pool or main actor.
/// - Operations (refresh, edits, undo/redo/revert) run one at a time in FIFO order.
/// - Manual edits carry the `wordsDigest` (and, for captions, the card's times) the UI saw and are refused if the
///   transcript or cards changed since. They are computed against the snapshot the user saw and saved with
///   `save(expectedVersion:expectedDigest:)`. On a conflict (fb wrote meanwhile) the session reloads, publishes
///   the change, re-applies the edit once on the new state (rebase) and saves again; if the transcript changed
///   meanwhile, or the second save conflicts too, it throws (`.user` / `.store(.conflict)`).
/// - Undo/redo/revert use `HistoryService` (shared `.history`, works across fb and the app). If the file changed
///   since the session's snapshot, they reload and throw `.store(.conflict)` instead of undoing an edit the user
///   hasn't seen yet.
public actor ProjectSession {
    public nonisolated let directory: URL
    public private(set) var snapshot: ProjectSnapshot
    public private(set) var content: SessionContent
    public private(set) var activity: [ProjectStore.Activity]
    public private(set) var historyState: HistoryState

    public static let debounce: Duration = .milliseconds(40)

    private let io: SessionIO
    private var derived: [String]
    private var activityOffset: UInt64
    private var watchers: [FileWatcher] = []
    private var continuations: [UUID: AsyncStream<SessionEvent>.Continuation] = [:]
    private var refreshScheduled = false
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var closed = false

    /// Loads the project and (with `watch`) starts watching it.
    public static func open(_ directory: URL, watch: Bool = true) async throws(PipelineError) -> ProjectSession {
        let dir = directory.standardizedFileURL
        let io = SessionIO()
        let loaded = try await io.run { () throws(PipelineError) in
            try SessionFiles.load(projectDir: dir, previousDigest: nil, previousDerived: nil, activityOffset: 0)
        }
        guard let content = loaded.content else { throw .user("cannot load \(dir.path)") }
        let session = ProjectSession(directory: dir, io: io, loaded: loaded, content: content)
        if watch { await session.startWatching() }
        return session
    }

    private init(directory: URL, io: SessionIO, loaded: SessionFiles.Loaded, content: SessionContent) {
        self.directory = directory
        self.io = io
        snapshot = loaded.snapshot
        self.content = content
        activity = loaded.activity.entries
        activityOffset = loaded.activity.offset
        historyState = loaded.history ?? HistoryState(head: loaded.snapshot.version, undoTarget: nil, redoTarget: nil)
        derived = loaded.derived
    }

    // MARK: - Events

    /// A new stream of events (one per subscriber; ends on `close()`).
    public func events() -> AsyncStream<SessionEvent> {
        let (stream, continuation) = AsyncStream<SessionEvent>.makeStream(bufferingPolicy: .unbounded)
        let id = UUID()
        if closed { continuation.finish() } else { continuations[id] = continuation }
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeContinuation(id) }
        }
        return stream
    }

    private func removeContinuation(_ id: UUID) { continuations[id] = nil }

    private func emit(_ event: SessionEvent) {
        for c in continuations.values { c.yield(event) }
    }

    /// Stops watching and finishes all event streams.
    public func close() {
        closed = true
        for w in watchers { w.cancel() }
        watchers = []
        for c in continuations.values { c.finish() }
        continuations = [:]
    }

    // MARK: - Watching

    private func startWatching() {
        let store = ProjectStore(directory: directory)
        let urls = [store.projectFile, store.activityFile, directory.appendingPathComponent("derived", isDirectory: true),
                    directory]
        watchers = urls.map { url in
            FileWatcher(url: url) { [weak self] in
                Task { await self?.fileChanged() }
            }
        }
        for w in watchers { w.start() }
    }

    private func fileChanged() {
        guard !refreshScheduled, !closed else { return }
        refreshScheduled = true
        Task {
            try? await Task.sleep(for: Self.debounce)
            await self.scheduledRefresh()
        }
    }

    private func scheduledRefresh() async {
        refreshScheduled = false
        _ = await exclusive { await self.refreshLocked() }
    }

    /// Re-reads the project now (normally the watchers do this). Returns true if the project changed.
    @discardableResult
    public func reload() async -> Bool {
        await exclusive { await self.refreshLocked() }
    }

    // MARK: - Exclusive operations

    private func acquire() async {
        if busy {
            await withCheckedContinuation { waiters.append($0) }
        } else {
            busy = true
        }
    }

    private func release() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }

    private func exclusive<T: Sendable>(_ body: () async -> T) async -> T {
        await acquire()
        defer { release() }
        return await body()
    }

    private func exclusive<T: Sendable>(_ body: () async throws(PipelineError) -> T) async throws(PipelineError) -> T {
        await acquire()
        defer { release() }
        return try await body()
    }

    /// Reads disk state and publishes differences. Caller holds the exclusive slot.
    @discardableResult
    private func refreshLocked() async -> Bool {
        let dir = directory, digest = snapshot.digest, derived = self.derived, offset = activityOffset
        let loaded: SessionFiles.Loaded
        do {
            loaded = try await io.run { () throws(PipelineError) in
                try SessionFiles.load(projectDir: dir, previousDigest: digest, previousDerived: derived, activityOffset: offset)
            }
        } catch {
            emit(.reloadFailed(error))
            return false
        }
        let old = snapshot
        let projectChanged = loaded.snapshot.digest != old.digest
        if loaded.activity.reset { activity = [] }
        activity += loaded.activity.entries
        activityOffset = loaded.activity.offset
        self.derived = loaded.derived
        if let content = loaded.content { self.content = content }
        if let history = loaded.history { historyState = history }
        if projectChanged {
            snapshot = loaded.snapshot
            let lo = min(old.version, loaded.snapshot.version), hi = max(old.version, loaded.snapshot.version)
            let related = activity.filter { $0.version > lo && $0.version <= hi }
            emit(.projectChanged(old: old, new: loaded.snapshot, activity: related))
        } else if loaded.content != nil {
            emit(.contentChanged)
        }
        if !loaded.activity.entries.isEmpty { emit(.activityAppended(loaded.activity.entries)) }
        return projectChanged
    }

    // MARK: - Manual edits

    /// Removes words `range` (indices into `content.transcript`) from the cut list. Command `cut`.
    @discardableResult
    public func removeWords(_ range: ClosedRange<Int>, wordsDigest: String?) async throws(PipelineError) -> ProjectSnapshot {
        try await edit(command: "cut") { project, content throws(PipelineError) in
            guard content.wordsDigest == wordsDigest else { throw Self.transcriptChanged }
            let words = try Self.words(content, range)
            project.cuts = CutEditor.removeWords(range, words: words, cuts: TimelineBuilder.effectiveCuts(project),
                                                 sourceId: content.sourceId)
            return "cut words \(range.lowerBound)–\(range.upperBound): \"\(Self.excerpt(words, range))\""
        }
    }

    /// Restores words `range` into the cut list. Command `restore`.
    @discardableResult
    public func restoreWords(_ range: ClosedRange<Int>, wordsDigest: String?) async throws(PipelineError) -> ProjectSnapshot {
        try await edit(command: "restore") { project, content throws(PipelineError) in
            guard content.wordsDigest == wordsDigest else { throw Self.transcriptChanged }
            let words = try Self.words(content, range)
            let duration = project.sources.first { $0.id == content.sourceId }?.duration
            project.cuts = CutEditor.restoreWords(range, words: words, cuts: TimelineBuilder.effectiveCuts(project),
                                                  sourceId: content.sourceId, sourceDuration: duration)
            return "restored words \(range.lowerBound)–\(range.upperBound): \"\(Self.excerpt(words, range))\""
        }
    }

    /// Sets the text of grouped card `card` (see `CaptionItem.card`); nil removes the override, "" hides the card.
    /// Command `caption-text`.
    @discardableResult
    public func setCaptionText(
        card: Int, text: String?, wordsDigest: String?, start: Double, end: Double
    ) async throws(PipelineError) -> ProjectSnapshot {
        try await edit(command: "caption-text") { project, content throws(PipelineError) in
            guard content.wordsDigest == wordsDigest else { throw Self.transcriptChanged }
            let cards = content.inputs.detailed.cards
            guard cards.indices.contains(card) else { throw .user("no caption card \(card)") }
            guard abs(cards[card].start - start) < 1e-6, abs(cards[card].end - end) < 1e-6 else {
                throw Self.captionsChanged
            }
            if let text {
                project.captions.overrides = CaptionOverrides.setting(text, card: card, in: project.captions.overrides,
                                                                      cards: cards) ?? project.captions.overrides
                return "caption \(card): \"\(text)\""
            }
            project.captions.overrides = CaptionOverrides.clearing(card: card, in: project.captions.overrides, cards: cards)
            return "caption \(card): reset"
        }
    }

    static let transcriptChanged = PipelineError.user("the transcript changed; nothing was changed, try again")
    static let captionsChanged = PipelineError.user("the captions changed; nothing was changed, try again")

    private static func words(_ content: SessionContent, _ range: ClosedRange<Int>) throws(PipelineError) -> [Word] {
        guard let words = content.inputs.words?.words else { throw .user("no transcript; run fb transcribe") }
        guard range.lowerBound >= 0, range.upperBound < words.count else {
            throw .user("word range \(range.lowerBound)–\(range.upperBound) is outside 0–\(words.count - 1)")
        }
        return words
    }

    private static func excerpt(_ words: [Word], _ range: ClosedRange<Int>) -> String {
        let text = words[range].map(\.text).joined(separator: " ")
        return text.count > 60 ? String(text.prefix(57)) + "..." : text
    }

    /// Applies `body` to the current snapshot and saves with digest check; on conflict reloads and rebases once.
    private func edit(
        command: String, _ body: @escaping (inout Project, SessionContent) throws(PipelineError) -> String
    ) async throws(PipelineError) -> ProjectSnapshot {
        try await exclusive { () throws(PipelineError) -> ProjectSnapshot in
            // `body` checks what the UI saw against `content`, so it rejects stale edits on both attempts.
            for attempt in 0..<2 {
                let base = snapshot
                var project = base.project
                let summary = try body(&project, content)
                let store = ProjectStore(directory: directory)
                let edited = project
                do throws(StoreError) {
                    let saved = try await io.run { () throws(StoreError) in
                        try store.save(edited, expectedVersion: base.version, expectedDigest: base.digest,
                                       command: command, summary: summary)
                    }
                    await refreshLocked()
                    return saved
                } catch {
                    switch error {
                    case .conflict, .modifiedExternally:
                        await refreshLocked()
                        if attempt == 1 { throw .store(.conflict(expected: base.version, found: snapshot.version)) }
                    default:
                        throw .store(error)
                    }
                }
            }
            throw .store(.conflict(expected: snapshot.version, found: snapshot.version))
        }
    }

    // MARK: - History

    /// Restores the state before the last change (any writer). Command `undo`.
    @discardableResult
    public func undo() async throws(PipelineError) -> ProjectSnapshot {
        try await history { s, v, d throws(PipelineError) in try s.undo(expectedVersion: v, expectedDigest: d) }
    }

    /// Re-applies the last undone change. Command `redo`.
    @discardableResult
    public func redo() async throws(PipelineError) -> ProjectSnapshot {
        try await history { s, v, d throws(PipelineError) in try s.redo(expectedVersion: v, expectedDigest: d) }
    }

    /// Writes the content of `version` as a new version. "Revert to before activity entry V" = `revert(to: V - 1)`.
    @discardableResult
    public func revert(to version: Int) async throws(PipelineError) -> ProjectSnapshot {
        try await history { s, v, d throws(PipelineError) in try s.revert(to: version, expectedVersion: v, expectedDigest: d) }
    }

    /// History entries, newest first.
    public func history(limit: Int = 50) async throws(PipelineError) -> [HistoryEntry] {
        let service = HistoryService(projectDir: directory)
        return try await io.run { () throws(PipelineError) in try service.list(limit: limit) }
    }

    private func history(
        _ op: @escaping @Sendable (HistoryService, Int, String) throws(PipelineError) -> ProjectSnapshot
    ) async throws(PipelineError) -> ProjectSnapshot {
        try await exclusive { () throws(PipelineError) -> ProjectSnapshot in
            let service = HistoryService(projectDir: directory)
            let version = snapshot.version, digest = snapshot.digest
            do throws(PipelineError) {
                let saved = try await io.run { () throws(PipelineError) in try op(service, version, digest) }
                await refreshLocked()
                return saved
            } catch {
                switch error {
                case .store(.conflict), .store(.modifiedExternally): await refreshLocked()
                default: break
                }
                throw error
            }
        }
    }
}
