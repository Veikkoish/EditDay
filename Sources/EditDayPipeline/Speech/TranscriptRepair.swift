import EditDayCore
import Foundation

/// `derived/words.json` can be made again from the engine's own transcript, the script and the corrections in
/// `project.json`. Without this, a project whose file is damaged or missing would not open or lose its transcript.
enum TranscriptRepair {
    static let damagedFile = "derived/words.damaged.json"

    /// Best effort, before a project is opened. A damaged file that cannot be made again is moved aside, so that the project
    /// opens and can be transcribed again.
    static func run(projectDir: URL, paths: EditDayPaths = EditDayPaths()) {
        let words = projectDir.appendingPathComponent(TranscriptFiles.wordsFile), fm = FileManager.default
        func readable(_ url: URL) -> WordTranscript? { try? TranscriptFiles.read(WordTranscript.self, url) }
        guard readable(words) == nil else { return }
        let store = ProjectStore(directory: projectDir)
        guard let held = try? store.acquireExclusive() else { return }
        defer { held.release() }
        guard readable(words) == nil, let project = try? store.load() else { return }

        if let transcript = project.transcript,
           let raw = readable(projectDir.appendingPathComponent(TranscriptFiles.rawFile(transcript.engine))) {
            let rebuilt = TranscriptFiles.rebuild(raw: raw, scriptPath: project.script?.path, corrections: transcript.corrections,
                                                  previousEngine: transcript.engine, projectDir: projectDir, paths: paths)
            // The caption cards point at words by index, and those have not changed.
            let cards = try? TranscriptFiles.read([CaptionCard].self, projectDir.appendingPathComponent(TranscriptFiles.captionsFile))
            guard (try? ManualTextSync.writeWords(rebuilt.transcript, applied: rebuilt.applied, previous: nil, projectDir: projectDir)) != nil
            else { return }
            if let cards, cards.allSatisfy({ ($0.lastWord ?? 0) < rebuilt.transcript.words.count }) {
                try? ManualTextSync.writeCards(cards, projectDir: projectDir)
            }
        } else if fm.fileExists(atPath: words.path) {
            // One set aside earlier stays: it may hold what this one does not.
            var aside = projectDir.appendingPathComponent(damagedFile), number = 2
            while fm.fileExists(atPath: aside.path) {
                aside = projectDir.appendingPathComponent("derived/words.damaged-\(number).json")
                number += 1
            }
            try? fm.moveItem(at: words, to: aside)
        }
    }
}
