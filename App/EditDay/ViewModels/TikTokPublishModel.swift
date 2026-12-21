import AppKit
import EditDayCore
import EditDayPipeline
import Foundation
import Observation

/// State of the TikTok side of the Publish tab. All work goes through `TikTokPublisher`.
@MainActor @Observable
final class TikTokPublishModel {
    enum State: Equatable {
        case loading
        case setupNeeded(String)
        case disconnected
        case connecting
        case noCurrentRender
        case ready
        case uploading(Double)
        case processing
        case done
        case failed(String, reconnect: Bool)
    }

    private(set) var preparingRender = false
    /// The render or upload running now, for the top bar.
    var work: WorkItem? {
        if preparingRender { return rendering.items.first }
        switch state {
        case .uploading(let fraction): return WorkItem(id: "tiktok", title: "Uploading to TikTok", fraction: min(1, fraction))
        case .processing: return WorkItem(id: "tiktok", title: "TikTok is processing", fraction: nil)
        default: return nil
        }
    }
    private let rendering = WorkTracker()
    private(set) var state: State
    private(set) var connected = false
    private(set) var displayName: String?
    private(set) var hasRender = false
    private(set) var sandboxNote = ""
    private(set) var notice: String?
    var caption = ""
    var confirmAgain = false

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

    var canPublish: Bool { (state == .ready || state == .noCurrentRender) }

    var busy: Bool {
        switch state {
        case .connecting, .uploading, .processing: true
        default: false
        }
    }

    func refresh() async {
        guard !frozen, !busy else { return }
        let paths = paths, directory = directory
        let (status, note) = await Task.detached {
            let publisher = TikTokPublisher.live(paths: paths)
            return (publisher.status(projectDir: directory), publisher.sandboxNote())
        }.value
        guard !busy else { return }
        if !draftLoaded {
            draftLoaded = true
            caption = status.caption ?? ""
        }
        sandboxNote = note
        connected = status.connected && !status.expired
        displayName = status.displayName
        hasRender = status.currentRender != nil
        if case .failed = state { return }
        if status.sentPublishId != nil, status.lastAttempt == .done || status.lastAttempt == nil {
            state = .done
        } else if !status.keysConfigured {
            state = .setupNeeded(status.setupMessage ?? "TikTok is not set up.")
        } else if !connected {
            state = .disconnected
        } else {
            state = hasRender ? .ready : .noCurrentRender
        }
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
        let paths = paths, directory = directory, caption = caption
        let previous = draftTask
        draftTask = Task.detached {
            await previous?.value
            try? TikTokPublisher.live(paths: paths).saveDraft(caption: caption, projectDir: directory)
        }
    }

    func copyCaption() {
        guard !caption.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(caption, forType: .string)
    }

    func connect() {
        guard !frozen, !busy else { return }
        state = .connecting
        let paths = paths
        task = Task {
            do {
                _ = try await TikTokPublisher.live(paths: paths).connect { url in
                    Task { @MainActor in _ = NSWorkspace.shared.open(url) }
                }
                state = .loading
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
                try await TikTokPublisher.live(paths: paths).disconnect()
                state = .loading
                await refresh()
            } catch {
                finish(with: error)
            }
        }
    }

    func publish(again: Bool = false) {
        guard !frozen, !busy, again || canPublish else { return }
        state = .uploading(0)
        notice = nil
        let paths = paths, directory = directory, caption = caption
        task = Task {
            do {

                await draftTask?.value
                try Task.checkCancellation()
                let needsRender = await Task.detached {
                    TikTokPublisher.live(paths: paths).status(projectDir: directory).currentRender == nil
                }.value
                try Task.checkCancellation()
                if needsRender {
                    preparingRender = true
                    let job = rendering.begin("Rendering for TikTok", fraction: 0)
                    let report = rendering.stepReporter(job)
                    defer { preparingRender = false; rendering.end(job) }
                    _ = try await RenderProject(paths: paths).run(
                        projectDir: directory, platform: "tiktok", progress: { report("Rendering for TikTok", $0) },
                        preparing: { report($0, $1) })
                    try Task.checkCancellation()
                }
                _ = try await TikTokPublisher.live(paths: paths).upload(projectDir: directory, caption: caption, again: again) { event in
                    Task { @MainActor [weak self] in self?.report(event) }
                }
                copyCaption()
                state = .done
            } catch {
                finish(with: error)
            }
        }
    }

    func cancel() { task?.cancel() }

    private func report(_ event: SocialProgress) {
        switch (state, event) {
        case (_, .notice(let text)): notice = text
        case (.uploading(let old), .uploading(let fraction)): state = .uploading(max(old, fraction))
        case (.uploading, .processing): state = .processing
        default: break
        }
    }

    private func finish(with error: any Error) {
        guard let error = error as? PipelineError else {
            state = .failed("Something went wrong. Try again.", reconnect: false)
            return
        }
        if case .publish(let publish) = error {
            state = .failed(publish == .cancelled ? "Cancelled. An interrupted upload resumes when you send it again." : publish.message,
                            reconnect: publish.needsReconnect)
        } else {
            state = .failed(error.message, reconnect: false)
        }
    }
}
