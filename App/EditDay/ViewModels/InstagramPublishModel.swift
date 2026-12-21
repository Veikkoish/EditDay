import AppKit
import EditDayCore
import EditDayPipeline
import Foundation
import Observation

/// State of the Instagram side of the Publish tab. All work goes through `InstagramPublisher`.
@MainActor @Observable
final class InstagramPublishModel {
    enum State: Equatable {
        case loading
        case setupNeeded(String)
        case disconnected
        case connecting
        case needsAccount
        case noCurrentRender
        case ready
        case uploading(Double)
        case processing
        case unknownOutcome(String)
        case done(account: String, permalink: String?)
        case failed(String, reconnect: Bool)
    }

    private(set) var preparingRender = false
    /// The render or upload running now, for the top bar.
    var work: WorkItem? {
        if preparingRender { return rendering.items.first }
        switch state {
        case .uploading(let fraction): return WorkItem(id: "instagram", title: "Uploading to Instagram", fraction: min(1, fraction))
        case .processing: return WorkItem(id: "instagram", title: "Instagram is processing", fraction: nil)
        default: return nil
        }
    }
    private let rendering = WorkTracker()
    private(set) var state: State
    private(set) var connected = false
    private(set) var accounts: [String] = []
    private(set) var account: String?
    /// The account of the newest attempt; what an unknown outcome is about.
    private(set) var attemptAccount: String?
    private(set) var daysLeft: Int?
    private(set) var hasRender = false
    var caption = ""
    var shareToFeed = true
    var confirmPost = false
    var confirmAgain = false
    var confirmRetry = false

    let directory: URL
    let paths: EditDayPaths
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var draftLoaded = false
    @ObservationIgnored private var draftTask: Task<Void, Never>?
    /// A fixed state for snapshots: nothing is read or written.
    @ObservationIgnored private let frozen: Bool

    /// Does no I/O; the view calls `refresh()` when it appears.
    init(directory: URL, paths: EditDayPaths, frozen: State? = nil) {
        self.directory = directory
        self.paths = paths
        self.frozen = frozen != nil
        state = frozen ?? .loading
    }

    var canPublish: Bool { (state == .ready || state == .noCurrentRender) && account != nil }

    var busy: Bool {
        switch state {
        case .connecting, .uploading, .processing: true
        default: false
        }
    }

    func refresh() async {
        guard !frozen, !busy else { return }
        let paths = paths, directory = directory
        let status = await Task.detached {
            InstagramPublisher.live(paths: paths).status(projectDir: directory)
        }.value
        guard !busy else { return }
        if !draftLoaded {
            draftLoaded = true
            caption = status.caption ?? ""
            shareToFeed = status.shareToFeed ?? true
        }
        connected = status.connected && !status.expired
        accounts = status.accounts
        account = status.account
        attemptAccount = status.attemptAccount
        daysLeft = status.daysLeft
        hasRender = status.currentRender != nil
        if case .failed = state { return }
        if status.lastAttempt == .publishAttempted || status.lastAttempt == .unknownOutcome {
            state = .unknownOutcome(Self.unknownMessage(status.attemptAccount))
        } else if let posted = status.postedAccount {
            state = .done(account: posted, permalink: status.permalink)
        } else if !status.keysConfigured {
            state = .setupNeeded(status.setupMessage ?? "Instagram is not set up.")
        } else if !connected {
            state = .disconnected
        } else if account == nil {
            state = .needsAccount
        } else {
            state = hasRender ? .ready : .noCurrentRender
        }
    }

    private static func unknownMessage(_ name: String?) -> String {
        "Instagram may already have posted this. Check \(name.map { "@\($0)" } ?? "your account") before trying again."
    }

    func dismissError() {
        state = .loading
        Task { await refresh() }
    }

    /// Waits for a queued draft save, which writes into the project folder.
    func finishDraftSaves() async { await draftTask?.value }

    /// Called on focus loss, never per keystroke. A busy lock is not an error.
    func saveDraft() {
        guard !frozen, draftLoaded, !busy else { return }
        let paths = paths, directory = directory, caption = caption, feed = shareToFeed
        let previous = draftTask
        draftTask = Task.detached {
            await previous?.value
            try? InstagramPublisher.live(paths: paths).saveDraft(caption: caption, shareToFeed: feed, projectDir: directory)
        }
    }

    func connect() {
        guard !frozen, !busy else { return }
        state = .connecting
        let paths = paths
        task = Task {
            do {
                _ = try await InstagramPublisher.live(paths: paths).connect { url in
                    Task { @MainActor in _ = NSWorkspace.shared.open(url) }
                }
                state = .loading
                await refresh()
            } catch {
                state = .loading
                await refresh()
                // Several accounts is not a failure here: the picker takes over.
                if connected, account == nil, !accounts.isEmpty { return }
                finish(with: error)
            }
        }
    }

    func select(_ username: String) {
        guard !frozen, !busy else { return }
        do {
            try InstagramPublisher.live(paths: paths).selectAccount(username)
            state = .loading
            Task { await refresh() }
        } catch {
            finish(with: error)
        }
    }

    func disconnect() {
        guard !frozen, !busy else { return }
        let paths = paths
        task = Task {
            do {
                try await InstagramPublisher.live(paths: paths).disconnect()
                state = .loading
                await refresh()
            } catch {
                finish(with: error)
            }
        }
    }

    /// The Publish button. It only asks; `post` runs after the dialog.
    func requestPost() {
        guard canPublish else { return }
        confirmPost = true
    }

    /// Only called from a confirmation dialog that names `confirmed`.
    func post(to confirmed: String, again: Bool = false, retryPublish: Bool = false) {
        guard !frozen, !busy else { return }
        state = .uploading(0)
        let paths = paths, directory = directory, caption = caption, feed = shareToFeed
        let pendingDraft = draftTask, selected = account
        task = Task {
            do {

                // A draft save holds the publish lock for a moment; let it finish first.
                await pendingDraft?.value
                try Task.checkCancellation()
                if retryPublish, confirmed != selected {
                    try InstagramPublisher.live(paths: paths).selectAccount(confirmed)
                    account = confirmed
                }
                let needsRender = await Task.detached {
                    InstagramPublisher.live(paths: paths).status(projectDir: directory).currentRender == nil
                }.value
                try Task.checkCancellation()
                if needsRender {
                    preparingRender = true
                    let job = rendering.begin("Rendering for Instagram", fraction: 0)
                    let report = rendering.stepReporter(job)
                    defer { preparingRender = false; rendering.end(job) }
                    _ = try await RenderProject(paths: paths).run(
                        projectDir: directory, platform: "instagram", progress: { report("Rendering for Instagram", $0) },
                        preparing: { report($0, $1) })
                    try Task.checkCancellation()
                }
                let result = try await InstagramPublisher.live(paths: paths).upload(
                    projectDir: directory, caption: caption, shareToFeed: feed, confirmAccount: confirmed,
                    again: again, retryPublish: retryPublish
                ) { event in
                    Task { @MainActor [weak self] in self?.report(event) }
                }
                state = .done(account: result.account, permalink: result.permalink)
            } catch {
                finish(with: error)
            }
        }
    }

    func cancel() { task?.cancel() }

    private func report(_ event: SocialProgress) {
        switch (state, event) {
        case (.uploading(let old), .uploading(let fraction)): state = .uploading(max(old, fraction))
        case (.uploading, .processing): state = .processing
        default: break
        }
    }

    private func finish(with error: any Error) {
        if error is CancellationError {
            state = .failed("Cancelled. An interrupted upload resumes when you publish again.", reconnect: false)
            return
        }
        guard let error = error as? PipelineError else {
            state = .failed("Something went wrong. Try again.", reconnect: false)
            return
        }
        if case .publish(let publish) = error {
            if case .socialUnknownOutcome = publish {
                attemptAccount = InstagramPublisher.live(paths: paths).status(projectDir: directory).attemptAccount
                state = .unknownOutcome(Self.unknownMessage(attemptAccount))
                return
            }
            state = .failed(publish == .cancelled ? "Cancelled. An interrupted upload resumes when you publish again." : publish.message,
                            reconnect: publish.needsReconnect)
        } else {
            state = .failed(error.message, reconnect: false)
        }
    }
}
