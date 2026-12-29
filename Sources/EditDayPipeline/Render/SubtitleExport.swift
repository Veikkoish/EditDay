import EditDayCore
import Foundation

public struct SubtitleSummary: Codable, Sendable, Equatable {
    public var file: String
    public var humanLines: [String] { ["subtitles \(file)"] }
}

public enum SubtitleFormat: String, Sendable, CaseIterable {
    case srt, vtt

    func text(_ captions: [RenderTimeline.Caption], language: SpeechLanguage) -> String? {
        self == .srt ? Subtitles.srt(captions) : Subtitles.vtt(captions, language: language)
    }
}

/// Writes the captions of a project as an `.srt` or `.vtt` file, timed to its export.
public enum SubtitleExport {
    /// `out` nil: `renders/<id>-v<version>.srt`, beside the video of the same version. The ending of `out` decides the format.
    public static func run(projectDir: URL, out: URL? = nil, format: SubtitleFormat = .srt,
                           language wanted: String? = nil) throws(PipelineError) -> SubtitleSummary {
        var project = try wrapStore { () throws(StoreError) in try ProjectStore(directory: projectDir).load() }
        if let wanted {
            let code = SpeechLanguage(wanted)?.code
            if let code, project.captions.translations.contains(where: { $0.language == code }) { project.captions.shown = code } else {
                project.captions.shown = nil
                let spoken = try RenderInputs.load(project: project, projectDir: projectDir).captionLanguage
                guard wanted == "original" || code == spoken.code else {
                    throw .user("the captions are not translated to \"\(wanted)\"; do that first with eday captions translate")
                }
            }
        }
        let inputs = try RenderInputs.load(project: project, projectDir: projectDir)
        let language = inputs.captionLanguage
        let format = out.flatMap { SubtitleFormat(rawValue: $0.pathExtension.lowercased()) } ?? format
        guard let text = format.text(inputs.timeline.shownCaptions, language: language) else {
            throw .user("The project has no captions to show. Run eday transcribe and eday captions first.")
        }
        let file = out ?? Self.file(beside: RenderProject.outputURL(project: inputs.project, preview: false, projectDir: projectDir), language: language, format: format)
        try write(text, to: file)
        return SubtitleSummary(file: RenderProject.display(file, projectDir: projectDir))
    }

    /// `video.srt`, or `video.fi.srt`: players and YouTube read the language from the name, as `.srt` cannot say it inside.
    static func file(beside video: URL, language: SpeechLanguage, format: SubtitleFormat = .srt) -> URL {
        let base = video.deletingPathExtension().lastPathComponent + (language.isEnglish ? "" : ".\(language.code)")
        return video.deletingLastPathComponent().appendingPathComponent("\(base).\(format.rawValue)")
    }

    /// Writes beside a video the user named. A file there that says something else may be theirs, so it stays and the
    /// subtitles get the next free name.
    static func writeBeside(_ text: String, at file: URL) throws(PipelineError) -> URL {
        let base = file.deletingPathExtension().lastPathComponent
        var target = file, number = 1
        while FileManager.default.fileExists(atPath: target.path), (try? Data(contentsOf: target)) != Data(text.utf8) {
            number += 1
            target = file.deletingLastPathComponent().appendingPathComponent("\(base)-\(number).\(file.pathExtension)")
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

extension RenderInputs {
    /// Language of the captions as they are shown.
    public var captionLanguage: SpeechLanguage { SpeechLanguage(stored: style.language) }
}
