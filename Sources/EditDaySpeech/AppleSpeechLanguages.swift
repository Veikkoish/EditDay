import EditDayCore
import Foundation
import Speech

/// Languages of Apple's on-device speech recognition. What is not on this Mac is free to download, but only when the user asks for it.
public enum AppleSpeechLanguages {
    public enum Status: String, Codable, Sendable { case installed, needsDownload, notSupported }

    public static func status(of language: SpeechLanguage) async -> Status {
        guard SpeechTranscriber.isAvailable, !language.isAuto, let locale = await locale(for: language) else { return .notSupported }
        return Set(await SpeechTranscriber.installedLocales.map(\.identifier)).contains(locale.identifier) ? .installed : .needsDownload
    }

    /// Installed ones, and those there to download. Without regions, as one of a language's kinds is enough.
    public static func all() async -> (installed: [SpeechLanguage], downloadable: [SpeechLanguage]) {
        guard SpeechTranscriber.isAvailable else { return ([], []) }
        func languages(_ locales: [Locale]) -> Set<SpeechLanguage> {
            Set(locales.compactMap { SpeechLanguage($0.identifier) }.compactMap { SpeechLanguage($0.code == "zh-Hant" ? $0.code : $0.base) })
        }
        let here = languages(await SpeechTranscriber.installedLocales)
        let more = languages(await SpeechTranscriber.supportedLocales).subtracting(here)
        return (here.sorted { $0.name < $1.name }, more.sorted { $0.name < $1.name })
    }

    /// Downloads what `language` needs, from Apple. Only ever because the user asked.
    public static func download(_ language: SpeechLanguage) async throws(SpeechError) {
        guard let locale = await locale(for: language) else {
            throw .engineUnavailable(engine: "apple", reason: "it does not know \(language.name)")
        }
        guard let request = try await request(for: transcriber(locale), language: language) else { return }
        do { try await request.downloadAndInstall() } catch {
            throw .engineUnavailable(engine: "apple", reason: "could not download \(language.name): \(error.localizedDescription)")
        }
    }

    static func missing(_ language: SpeechLanguage) -> String {
        "\(language.name) is not on this Mac yet. Download it (free, from Apple) in EditDay's settings or with eday languages --download \(language.code)"
    }

    static func transcriber(_ locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange, .transcriptionConfidence])
    }

    /// Nil when everything is here. Asking downloads nothing.
    static func request(for transcriber: SpeechTranscriber, language: SpeechLanguage) async throws(SpeechError) -> AssetInstallationRequest? {
        do { return try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) } catch {
            throw .engineUnavailable(engine: "apple", reason: "speech assets for \(language.name) unavailable: \(error.localizedDescription)")
        }
    }

    static func locale(for language: SpeechLanguage) async -> Locale? {
        let wanted = Locale(identifier: identifier(language))
        if let same = await SpeechTranscriber.supportedLocale(equivalentTo: wanted) { return same }
        // Any kind of the language is better than none: Swiss French for a Mac that has only French French.
        return await SpeechTranscriber.supportedLocales.filter { $0.language.languageCode == wanted.language.languageCode }
            .min { $0.identifier < $1.identifier }
    }

    /// The kind to take when none is chosen.
    static func identifier(_ language: SpeechLanguage) -> String {
        switch language.code {
        case "en": "en-US"
        case "zh": "zh-CN"
        case "zh-Hant": "zh-TW"
        case "yue": "yue-CN"
        case "de": "de-DE"
        case "es": "es-ES"
        case "fr": "fr-FR"
        case "it": "it-IT"
        case "ja": "ja-JP"
        case "ko": "ko-KR"
        case "pt": "pt-BR"
        default: language.code
        }
    }
}
