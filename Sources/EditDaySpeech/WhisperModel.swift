import EditDayCore
import Foundation

/// What a whisper.cpp model file can hear. Models whose name ends in `.en` were made for English alone.
public enum WhisperModel {
    /// Size of the word list from which on a model knows more than English (`is_multilingual` in whisper.cpp).
    static let multilingualVocabulary = 51865

    /// Nil when the file is not there or is no whisper.cpp model: whisper-cli will say what is wrong.
    public static func languages(at url: URL) -> [SpeechLanguage]? {
        guard let count = vocabulary(at: url) else { return nil }
        let stem = url.deletingPathExtension().lastPathComponent
        guard count >= multilingualVocabulary, !stem.hasSuffix(".en"), !stem.contains(".en-") else { return [.english] }
        // The newest models added Cantonese, at the end of the list.
        return SpeechLanguage.whisper.prefix(99 + count - multilingualVocabulary).compactMap { SpeechLanguage($0) }
    }

    /// Why `language` cannot be heard with the model at `url`, or nil.
    public static func problem(with language: SpeechLanguage, at url: URL) -> String? {
        guard !language.isEnglish, let languages = languages(at: url) else { return nil }
        let name = url.lastPathComponent
        if languages == [.english] {
            return "the installed model \(name) only knows English. For \(language.isAuto ? "other languages" : language.name) put a multilingual model"
                + " such as ggml-large-v3-turbo.bin in \(url.deletingLastPathComponent().path)"
        }
        guard !language.isAuto, !languages.contains(where: { $0.base == language.base }) else { return nil }
        return "the installed model \(name) does not know \(language.name)"
    }

    /// The header is "ggml" as a little-endian number, then the size of the word list.
    static func vocabulary(at url: URL) -> Int? {
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        guard let head = try? file.read(upToCount: 8), head.count == 8, Array(head.prefix(4)) == Array("lmgg".utf8) else { return nil }
        return head.suffix(4).reversed().reduce(0) { $0 << 8 | Int($1) }
    }
}
