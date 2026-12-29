import EditDayCore
import EditDayMedia
import Foundation
import Synchronization

/// Enhanced voices of the timeline (`VoiceSound`), a file for every recording that is heard. The preview uses those that are there and
/// plays the others as recorded; the app and an export make what is missing.
public enum VoiceCache {
    static let jobs = SharedJobs<URL?, RenderError>()

    struct Wanted: Equatable {
        enum Sound: Equatable { case source(String), track(UUID) }
        let sound: Sound
        /// The original, never a preview proxy: both have the same sound.
        let file: URL
    }

    /// `mix`: what plays, when that is not all of the project's.
    static func wanted(_ inputs: RenderInputs, mix: ProjectAudio? = nil) -> [Wanted] {
        guard let mix = mix ?? inputs.project.audioMix, mix.enhancement != nil, let dir = inputs.projectDir else { return [] }
        var out: [Wanted] = []
        let playing = Set(inputs.timeline.segments.filter { $0.freeze == nil }.map(\.sourceId))
        if mix.enhancesCamera {
            let heard = Set(inputs.timeline.segments.filter { $0.freeze == nil && $0.includeAudio != false }.map(\.sourceId))
            out += inputs.project.sources.filter { heard.contains($0.id) && $0.hasAudio != false }
                .map { Wanted(sound: .source($0.id), file: dir.appendingPathComponent($0.path)) }
        }
        out += mix.enhancedTracks.filter { ($0.referenceSource.map(playing.contains) ?? true) && !RenderInputs.isOutside(asset: $0.asset, projectDir: dir) }
            .map { Wanted(sound: .track($0.id), file: dir.appendingPathComponent($0.asset)) }
        return out
    }

    /// What is made already. Looks at files: not for the main thread.
    public static func existing(_ inputs: RenderInputs, mix: ProjectAudio? = nil) -> VoiceFiles {
        var out = VoiceFiles()
        guard let amount = (mix ?? inputs.project.audioMix)?.enhancement else { return out }
        for w in wanted(inputs, mix: mix) {
            guard let made = VoiceSound.existing(of: w.file, amount: amount) else { continue }
            switch w.sound {
            case .source(let id): out.sources[id] = made
            case .track(let id): out.tracks[id] = made
            }
        }
        return out
    }

    /// Files that will never have one, because they have no sound.
    private static let silent = Mutex<Set<URL>>([])

    private static func missing(_ inputs: RenderInputs, mix: ProjectAudio?) -> [(file: URL, made: URL)] {
        guard let amount = (mix ?? inputs.project.audioMix)?.enhancement else { return [] }
        var seen = Set<URL>()
        return wanted(inputs, mix: mix).compactMap { w in
            guard seen.insert(w.file).inserted, let made = VoiceSound.location(of: w.file, amount: amount), !silent.withLock({ $0.contains(made) }),
                  !FileManager.default.fileExists(atPath: made.path) else { return nil }
            return (w.file, made)
        }
    }

    /// Whether a voice still plays as recorded although it should not.
    public static func isMissing(_ inputs: RenderInputs) -> Bool { !missing(inputs, mix: nil).isEmpty }

    /// What decides which files there are, to tell whether a failure is worth another try.
    public static func wish(_ inputs: RenderInputs) -> String {
        wanted(inputs).map(\.file.path).joined(separator: "\n") + "\n" + (inputs.project.audioMix?.enhancement.map(VoiceEnhance.text) ?? "")
    }

    /// Makes what the timeline needs, file by file. True when something was made.
    @discardableResult
    public static func ensure(_ inputs: RenderInputs, mix: ProjectAudio? = nil, progress: (@Sendable (Double) -> Void)? = nil) async throws(PipelineError) -> Bool {
        guard let amount = (mix ?? inputs.project.audioMix)?.enhancement else { return false }
        let files = await Task.detached { missing(inputs, mix: mix) }.value
        for (n, item) in files.enumerated() {
            let made: URL?
            do throws(RenderError) {
                made = try await jobs.run(item.made, cancelled: .cancelled, progress: { progress?((Double(n) + $0) / Double(files.count)) }) { report in
                    do throws(RenderError) { return .success(try await VoiceSound.make(of: item.file, amount: amount, progress: report)) } catch { return .failure(error) }
                }
            } catch { throw .render(Task.isCancelled ? .cancelled : error) }
            if Task.isCancelled { throw .render(.cancelled) }
            if made == nil { silent.withLock { _ = $0.insert(item.made) } }
        }
        return !files.isEmpty
    }
}
