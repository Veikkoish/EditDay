import EditDayCore
import EditDayPipeline
import Foundation

/// The spoken language of the project, and its captions in other languages.
extension ProjectModel {
    func setLanguage(_ language: SpeechLanguage) {
        let base = base
        perform { s throws(PipelineError) in try await s.setLanguage(language, expected: base) }
    }

    func showCaptions(in language: SpeechLanguage?) {
        editingCaption = nil
        let base = base
        perform { s throws(PipelineError) in try await s.showCaptions(in: language, expected: base) }
    }

    func addTranslation(_ language: SpeechLanguage) {
        editingCaption = nil
        let base = base
        perform { s throws(PipelineError) in try await s.addTranslation(language, expected: base) }
    }

    func removeTranslation(_ language: SpeechLanguage) {
        editingCaption = nil
        let base = base
        perform { s throws(PipelineError) in try await s.removeTranslation(language, expected: base) }
    }

    /// The text a field for this caption changes: the translation while one is shown, else the caption's own.
    func editedText(_ item: CaptionItem) -> String {
        let text = content.shownTranslation == nil ? item.text : content.translationUnit(of: item.id)?.text ?? ""
        // The line breaks of an imported line are made again when it is saved; the field has one line.
        return SubtitleImport.unwrapped(text)
    }

    /// Return on an empty field says that the text before it stays, where nothing was written yet.
    func isUnchanged(_ draft: String, _ item: CaptionItem, submitted: Bool) -> Bool {
        guard draft == editedText(item) else { return false }
        guard submitted, draft.isEmpty, let unit = content.translationUnit(of: item.id) else { return true }
        return unit.text != nil
    }

    func editTarget(_ item: CaptionItem) -> CaptionTarget? {
        var target = captionTarget(item)
        if let language = content.shownTranslation {
            guard let unit = content.translationUnit(of: item.id) else { return nil }
            target?.translation = CaptionTarget.Translation(language: language, unit: unit.index)
        }
        return target
    }

    /// What an empty field says.
    var captionPrompt: String {
        content.shownTranslation.map { "\($0.name) (empty keeps the caption before it)" } ?? "Caption text (empty hides the caption)"
    }
}
