import EditDayCore
import Foundation

/// Captions in other languages (`CaptionTranslations`), one history version per change (command `caption-translation`).
extension ProjectSession {
    /// Sets the texts of captions by their number (`CaptionTranslations.Unit.index`, the position in `SessionContent.captions`).
    @discardableResult
    public func setTranslations(_ texts: [Int: String], language: SpeechLanguage, wordsDigest: String?, expected: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        try Self.check(language, content)
        guard !texts.isEmpty else { return snapshot }
        return try await edit(command: "caption-translation", expected: expected) { project, content throws(PipelineError) in
            guard content.wordsDigest == wordsDigest else { throw Self.transcriptChanged }
            let unknown = CaptionTranslations.set(texts, language: language, project: &project, detailed: content.inputs.detailed, words: content.inputs.words?.words)
            guard unknown.isEmpty else {
                throw .user("no caption \(unknown.prefix(5).map(String.init).joined(separator: ", ")); see eday captions translate \(language.code)")
            }
            return "\(language.name) for \(texts.count) caption\(texts.count == 1 ? "" : "s")"
        }
    }

    /// An empty translation, shown, to be filled in.
    @discardableResult
    public func addTranslation(_ language: SpeechLanguage, expected: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        try Self.check(language, content)
        return try await edit(command: "caption-translation", expected: expected) { project, _ throws(PipelineError) in
            if !project.captions.translations.contains(where: { $0.language == language.code }) {
                project.captions.translations.append(Captions.Translation(language: language.code))
            }
            project.captions.shown = language.code
            return "captions in \(language.name)"
        }
    }

    /// Draws and exports the captions in `language`; nil = as they are.
    @discardableResult
    public func showCaptions(in language: SpeechLanguage?, expected: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        if let language, !snapshot.project.captions.translations.contains(where: { $0.language == language.code }) {
            throw .user("the captions have no \(language.name) translation yet; make one with eday captions translate \(language.code)")
        }
        guard EditBase(snapshot) == expected else { throw Self.staleEdit }
        guard snapshot.project.captions.shown != language?.code else { return snapshot }
        return try await edit(command: "caption-translation", expected: expected) { project, _ throws(PipelineError) in
            project.captions.shown = language?.code
            return language.map { "captions in \($0.name)" } ?? "captions as spoken"
        }
    }

    @discardableResult
    public func removeTranslation(_ language: SpeechLanguage, expected: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        guard snapshot.project.captions.translations.contains(where: { $0.language == language.code }) else {
            throw .user("the captions have no \(language.name) translation")
        }
        return try await edit(command: "caption-translation", expected: expected) { project, _ throws(PipelineError) in
            project.captions.translations.removeAll { $0.language == language.code }
            if project.captions.shown == language.code { project.captions.shown = nil }
            return "removed the \(language.name) captions"
        }
    }

    private static func check(_ language: SpeechLanguage, _ content: SessionContent) throws(PipelineError) {
        guard !language.isAuto else { throw .user("say which language the translation is in") }
        guard language != content.inputs.words?.spoken else { throw .user("the captions are in \(language.name) already; change their text instead (eday text)") }
    }
}

extension SessionContent {
    /// What there is to translate, with what `language` has so far.
    public func translation(_ language: SpeechLanguage) -> [CaptionTranslations.Unit] {
        CaptionTranslations.units(language, project: inputs.project, detailed: inputs.detailed, words: inputs.words?.words)
    }

    /// The unit `captions[index]` belongs to, in the translation that is shown.
    public func translationUnit(of index: Int) -> CaptionTranslations.Unit? {
        let owners = CaptionTranslations.owners(inputs.detailed)
        guard let language = shownTranslation, owners.indices.contains(index) else { return nil }
        return translation(language).first { $0.index == owners[index] }
    }

    /// Languages the captions are translated to, in the order they were added.
    public var translationLanguages: [SpeechLanguage] { inputs.project.captions.translations.compactMap { SpeechLanguage($0.language) } }
    /// The one that is drawn; nil = as spoken.
    public var shownTranslation: SpeechLanguage? { inputs.timeline.translated == nil ? nil : inputs.project.captions.shown.flatMap(SpeechLanguage.init) }
}
