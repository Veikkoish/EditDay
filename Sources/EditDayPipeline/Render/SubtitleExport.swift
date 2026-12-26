import EditDayCore
import Foundation

public struct SubtitleSummary: Codable, Sendable, Equatable {
    public var file: String
    public var humanLines: [String] { ["subtitles \(file)"] }
}

/// Writes the captions of a project as an `.srt` file, timed to its export.
public enum SubtitleExport {
    /// `out` nil: `renders/<id>-v<version>.srt`, beside the video of the same version.
    public static func run(projectDir: URL, out: URL? = nil) throws(PipelineError) -> SubtitleSummary {
        let inputs = try RenderInputs.load(projectDir: projectDir)
        guard let text = Subtitles.srt(inputs.timeline.shownCaptions) else { throw .user("The project has no captions to show. Run eday transcribe and eday captions first.") }
        let file = out ?? RenderProject.outputURL(project: inputs.project, preview: false, projectDir: projectDir)
            .deletingPathExtension().appendingPathExtension("srt")
        try write(text, to: file)
        return SubtitleSummary(file: RenderProject.display(file, projectDir: projectDir))
    }

    /// Writes beside a video the user named. A file there that says something else may be theirs, so it stays and the
    /// subtitles get the next free name.
    static func writeBeside(_ text: String, at file: URL) throws(PipelineError) -> URL {
        let base = file.deletingPathExtension().lastPathComponent
        var target = file, number = 1
        while FileManager.default.fileExists(atPath: target.path), (try? Data(contentsOf: target)) != Data(text.utf8) {
            number += 1
            target = file.deletingLastPathComponent().appendingPathComponent("\(base)-\(number).srt")
        }
        try write(text, to: target)
        return target
    }

    static func write(_ text: String, to file: URL) throws(PipelineError) {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file, options: .atomic)
        } catch { throw .user("Cannot write \(file.path): \(error.localizedDescription)") }
    }
}
