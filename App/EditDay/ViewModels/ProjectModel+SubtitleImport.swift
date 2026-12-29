import AppKit
import EditDayCore
import EditDayPipeline
import UniformTypeIdentifiers

extension ProjectModel {
    /// Asks for a file and puts it in, one undo step. Nil when nothing was chosen or it could not be done (the error is shown).
    /// `language` other than the spoken one: as that translation.
    func importSubtitles(as language: SpeechLanguage? = nil) async -> SubtitleImportSummary? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["srt", "vtt"].compactMap { UTType(filenameExtension: $0) }
        panel.message = language.map { "Choose the \($0.name) subtitles (.srt or .vtt)" } ?? "Choose subtitles (.srt or .vtt)"
        panel.prompt = "Import"
        guard panel.runModal() == .OK, let file = panel.url else { return nil }
        editingCaption = nil
        do throws(PipelineError) {
            return try await session.importSubtitles(file, language: language, expected: base)
        } catch {
            errorMessage = error.message
            return nil
        }
    }

    func useAutomaticCaptions() {
        editingCaption = nil
        let base = base
        perform { s throws(PipelineError) in try await s.useAutomaticCaptions(expected: base) }
    }
}
