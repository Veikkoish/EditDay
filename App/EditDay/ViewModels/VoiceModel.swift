import EditDayCore
import EditDayPipeline
import Foundation
import Observation

/// Makes the enhanced voice in the background when it is switched on, changed or lost, and swaps it into the preview when it is
/// there. Until then the voice plays as recorded.
@MainActor @Observable
final class VoiceModel {
    enum State: Equatable {
        case ready
        case making(Double)
        /// Why the voice still plays as recorded.
        case failed(String)
    }

    private(set) var state = State.ready
    @ObservationIgnored weak var project: ProjectModel?
    /// What is being made, or could not be.
    @ObservationIgnored private var wish: String?
    @ObservationIgnored private var work: Task<Void, Never>?

    func close() {
        work?.cancel()
        project = nil
    }

    func cancel() { work?.cancel() }

    func retry() {
        wish = nil
        makeMissing()
    }

    func makeMissing() {
        guard let project, project.sectionPreparationEnabled else { return }
        let inputs = project.content.enhancing(also: project.playback.solo).inputs
        guard inputs.project.audioMix?.enhancement != nil else {
            wish = nil
            work?.cancel()
            state = .ready
            return
        }
        let new = VoiceCache.wish(inputs)
        // Being made already, or failed: not the same over and over.
        guard new != wish else { return }
        wish = new
        let before = work
        before?.cancel()
        work = Task { [weak self] in
            // One after the other, so that an amount passed by does not finish after the one chosen.
            await before?.value
            guard !Task.isCancelled, await Task.detached(operation: { VoiceCache.isMissing(inputs) }).value else {
                self?.finish(new, .ready)
                return
            }
            await self?.make(inputs, new)
        }
    }

    private func make(_ inputs: RenderInputs, _ mine: String) async {
        guard let project, wish == mine else { return }
        let id = project.work.begin("Enhancing the voice", fraction: 0) { [weak self] in self?.cancel() }
        defer { project.work.end(id) }
        state = .making(0)
        let report = project.work.reporter(id)
        do throws(PipelineError) {
            try await VoiceCache.ensure(inputs) { done in
                report(done)
                Task { @MainActor [weak self] in
                    guard let self, self.wish == mine, case .making = self.state else { return }
                    self.state = .making(done)
                }
            }
            guard wish == mine, self.project != nil else { return }
            finish(mine, .ready)
            project.playback.rebuild(session: project.session, debounce: false)
        } catch {
            if case .render(.cancelled) = error { finish(mine, .failed("Stopped. The voice plays as recorded; an export still enhances it.")) } else {
                finish(mine, .failed(error.message))
            }
        }
    }

    /// Files can be thrown away later, so what is ready is looked at again with the next change.
    private func finish(_ mine: String, _ new: State) {
        guard wish == mine else { return }
        state = new
        if new == .ready { wish = nil }
    }

    /// For snapshots, which do not wait.
    func showStill(_ state: State) { self.state = state }
}
