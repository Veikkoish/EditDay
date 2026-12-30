import EditDayCore
import Foundation
import Observation

/// The app's search for sound effects: the user's folder and the web in one list. It asks the web only when told to.
@MainActor @Observable
public final class SoundBrowser {
    public enum Phase: Equatable, Sendable { case idle, searching, found, nothing(String), failed(String) }

    public var query = ""
    public private(set) var kind: SoundEffectKind?
    public private(set) var phase = Phase.idle
    public private(set) var results: [SoundResult] = []
    /// Why the web gave nothing, while the folder did.
    public private(set) var note: String?
    /// The result that is being loaded.
    public private(set) var loading: String?

    @ObservationIgnored private let sounds: SoundEffects
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var asked = ""

    public init(sounds: SoundEffects = SoundEffects()) { self.sounds = sounds }

    /// Fixed results, for snapshots.
    public init(still results: [SoundResult], kind: SoundEffectKind?) {
        sounds = SoundEffects()
        self.results = results; self.kind = kind
        phase = .found
    }

    public var folder: URL? { try? sounds.folder() }

    public func search(_ kind: SoundEffectKind) {
        query = ""
        find(kind.rawValue)
    }

    public func search() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { find(text) }
    }

    private func find(_ text: String) {
        task?.cancel()
        (kind, phase, results, note, asked) = (SoundEffectKind(named: text), .searching, [], nil, text)
        task = Task {
            do throws(PipelineError) {
                let found = try await sounds.search(text, limit: 30)
                guard !Task.isCancelled else { return }
                (results, note) = (found.results, found.note)
                phase = found.results.isEmpty ? found.note.map(Phase.failed) ?? .nothing(text) : .found
            } catch {
                guard !Task.isCancelled else { return }
                phase = .failed(error.message)
            }
        }
    }

    /// Where a result can be listened to.
    public func address(of sound: SoundResult) async throws(PipelineError) -> URL { try await sounds.listen(to: sound) }

    /// The result as something to put at `time`; from the web it is loaded into the folder first. Nil while another one loads.
    public func placement(_ sound: SoundResult, at time: Double) async throws(PipelineError) -> SoundEffectPlacement? {
        guard loading == nil else { return nil }
        loading = sound.id
        defer { loading = nil }
        let kind = kind, text = asked
        let file = try await sounds.file(of: sound, query: kind?.query ?? text)
        if let i = results.firstIndex(where: { $0.id == sound.id }) { results[i].path = file.path }
        return SoundEffectPlacement(file: file, kind: kind?.rawValue ?? SoundEffects.guess(text + " " + sound.title), time: time)
    }
}
