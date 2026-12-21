import AppKit
import EditDayCore
import EditDayPipeline
import Foundation
import Observation

/// State of the Publish tab. All work goes through `YouTubePublisher`.
@MainActor @Observable
final class PublishModel {
    enum State: Equatable {
        case setupNeeded(String)
        case disconnected
        case connecting
        /// Signed in; the project state is still being read.
        case connected(String)
        case noCurrentRender
        case ready
        case uploading(Double)
        case done(YouTubeStatus.Upload)
        case failed(String, reconnect: Bool)
    }

    private(set) var preparingRender = false
    /// The render or upload running now, for the top bar.
    var work: WorkItem? {
        if preparingRender { return rendering.items.first }
        switch state {
        case .uploading(let fraction): return WorkItem(id: "youtube", title: "Uploading to YouTube", fraction: min(1, fraction))
        default: return nil
        }
    }
    private let rendering = WorkTracker()
    private(set) var state: State
    private(set) var channel: String?
    private(set) var connected = false
    private(set) var hasRender = false
    var title = ""
    var description = ""
    var privacy = YouTubePrivacy.private
    var confirmAgain = false
    /// The last failure can only be passed by a confirmed "upload again".
    private(set) var offerAgain = false

    let directory: URL
    let paths: EditDayPaths
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var draftTask: Task<Void, Never>?
    @ObservationIgnored private var draftsLoaded = false
    /// A fixed state for snapshots: nothing is read or written.
    @ObservationIgnored private let frozen: Bool

    /// Does no I/O; the view calls `refresh()` when it appears.
    init(directory: URL, paths: EditDayPaths, frozen: State? = nil) {
        self.directory = directory
        self.paths = paths
        self.frozen = frozen != nil
        state = frozen ?? .connected("")
    }

    var canPublish: Bool { (state == .ready || state == .noCurrentRender) }

    var busy: Bool {
        switch state {
        case .connecting, .uploading: true
        default: false
        }
    }

    func refresh() async {
        guard !frozen, !busy else { return }
        let paths = paths, directory = directory
        let (status, drafts) = await Task.detached {
            let publisher = YouTubePublisher.live(paths: paths)
            return (publisher.status(projectDir: directory), publisher.drafts(projectDir: directory))
        }.value
        guard !busy else { return }
        if !draftsLoaded {
            draftsLoaded = true
            title = drafts?.title ?? ""
            description = drafts?.description ?? ""
        }
        channel = status.channelTitle
        connected = status.connected
        hasRender = status.currentRender != nil
        if case .failed = state { return }
        if let upload = status.lastUpload, upload.state == .done, upload.url != nil {
            state = .done(upload)
        } else if !status.clientConfigured {
            state = .setupNeeded(status.setupMessage ?? "YouTube is not set up.")
        } else if !status.connected {
            state = .disconnected
        } else {
            state = hasRender ? .ready : .noCurrentRender
        }
    }

    func dismissError() {
        state = .connected(channel ?? "")
        Task { await refresh() }
    }

    /// Waits for a queued draft save, which writes into the project folder.
    func finishDraftSaves() async { await draftTask?.value }

    /// Called on focus loss and before an upload, never per keystroke. A busy lock is not an error.
    func saveDrafts() {
        guard !frozen, draftsLoaded, !busy else { return }
        let paths = paths, directory = directory
        let drafts = PublishDrafts(title: title, description: description, privacy: privacy)
        let previous = draftTask
        draftTask = Task.detached {
            await previous?.value
            try? YouTubePublisher.live(paths: paths).saveDrafts(drafts, projectDir: directory)
        }
    }

    func connect() {
        guard !frozen, !busy else { return }
        state = .connecting
        let paths = paths
        task = Task {
            do {
                _ = try await YouTubePublisher.live(paths: paths).connect { url in
                    Task { @MainActor in _ = NSWorkspace.shared.open(url) }
                }
                state = .connected("")
                await refresh()
            } catch {
                finish(with: error)
            }
        }
    }

    func disconnect() {
        guard !frozen, !busy else { return }
        let paths = paths
        task = Task {
            do {
                try await YouTubePublisher.live(paths: paths).disconnect()
                state = .connected("")
                await refresh()
            } catch {
                finish(with: error)
            }
        }
    }

    func publish(again: Bool = false) {
        guard !frozen, !busy, again || canPublish else { return }
        let drafts = PublishDrafts(title: title, description: description, privacy: privacy)
        state = .uploading(0)
        offerAgain = false
        let paths = paths, directory = directory
        task = Task {
            do {

                await draftTask?.value
                let needsRender = await Task.detached {
                    YouTubePublisher.live(paths: paths).status(projectDir: directory).currentRender == nil
                }.value
                try Task.checkCancellation()
                if needsRender {
                    preparingRender = true
                    let job = rendering.begin("Rendering for YouTube", fraction: 0)
                    let report = rendering.stepReporter(job)
                    defer { preparingRender = false; rendering.end(job) }
                    _ = try await RenderProject(paths: paths).run(
                        projectDir: directory, platform: "youtube", progress: { report("Rendering for YouTube", $0) },
                        preparing: { report($0, $1) })
                    try Task.checkCancellation()
                }
                let result = try await YouTubePublisher.live(paths: paths)
                    .upload(projectDir: directory, drafts: drafts, again: again) { fraction in
                        Task { @MainActor [weak self] in self?.report(fraction) }
                    }
                state = .done(.init(state: .done, videoId: result.videoId, url: result.url,
                                    studioURL: result.studioURL, privacy: result.privacy, channel: result.channel))
            } catch {
                finish(with: error)
            }
        }
    }

    func cancel() { task?.cancel() }

    private func report(_ fraction: Double) {
        if case .uploading(let old) = state { state = .uploading(max(old, fraction)) }
    }

    private func finish(with error: any Error) {
        guard let error = error as? PipelineError else {
            state = .failed("Something went wrong. Try again.", reconnect: false)
            return
        }
        if case .publish(let publish) = error {
            offerAgain = publish == .unknownOutcome
            state = .failed(publish == .cancelled ? "Cancelled. An interrupted upload resumes when you publish again." : publish.message,
                            reconnect: publish.needsReconnect)
        } else {
            state = .failed(error.message, reconnect: false)
        }
    }
}
