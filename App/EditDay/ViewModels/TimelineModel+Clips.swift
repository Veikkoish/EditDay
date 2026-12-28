import EditDayCore
import EditDayPipeline
import Foundation

/// The preview while trimming, and reversing clips.
extension TimelineModel {
    // MARK: - Trim preview

    func beginTrimPreview(_ target: PrecisionTarget) {
        guard let project else { return }
        let content = project.content, proxies = project.playback.useProxies
        switch target {
        case .picture, .graphic:
            project.playback.beginTrim { () throws(PipelineError) in
                try await PreviewBuilder.makeTrimItem(content: content, target: target, useProxies: proxies)
            }
        case .caption, .audio: project.playback.beginTrim()
        }
    }

    /// `t` is the edge in output time. The end edge shows the last frame that stays.
    func showTrimPreview(_ target: PrecisionTarget, edge: PrecisionEdge, at t: Double) {
        guard let project else { return }
        let frame = edge == .end ? t - frames.seconds(1) : t
        if case .picture(let id) = target {
            guard let entry = project.content.map.entries.first(where: { $0.cutID == id }) else { return }
            // The trim item is the whole take from its first frame, at the clip's speed.
            project.playback.showTrim(at: entry.isFrozen ? 0 : entry.pace.length(from: 0, to: entry.sourceIn) + frame - entry.outputStart)
        } else {
            project.playback.showTrim(at: frame)
        }
    }

    // MARK: - Reverse

    func canReverse(_ target: PrecisionTarget) -> Bool {
        project.map { ProjectSession.canReverse(target, in: $0.content.inputs.project) } ?? false
    }

    func isReversed(_ target: PrecisionTarget) -> Bool {
        project.map { ProjectSession.isReversed(target, in: $0.content.inputs.project) } ?? false
    }

    func reverse(_ targets: some Collection<PrecisionTarget>) {
        guard let project, !reversing else { return }
        let clips = targets.filter { canReverse($0) && !isLocked($0) }
        guard !clips.isEmpty else { return }
        reversing = true
        project.playback.pause()
        project.statusLine = nil
        var task: Task<Void, Never>?
        let job = project.work.begin(clips.count == 1 ? "Reversing clip" : "Reversing \(clips.count) clips", fraction: 0) { task?.cancel() }
        let report = project.work.reporter(job)
        task = Task {
            let ok = await project.commit { session throws(PipelineError) in try await session.reverseClips(clips, progress: report) }
            if Task.isCancelled, !ok { project.errorMessage = nil }
            reversing = false
            project.work.end(job)
            project.statusLine = ok ? "Reversed. ⌘Z undoes it." : nil
        }
    }
}
