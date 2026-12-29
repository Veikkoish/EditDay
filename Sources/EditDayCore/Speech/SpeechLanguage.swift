import Foundation

/// A spoken language, as a code such as `fi`, `pt-BR` or `zh-Hant`, or `auto` to have it detected.
public struct SpeechLanguage: Hashable, Sendable {
    public let code: String

    private init(code: String) { self.code = code }

    public static let english = SpeechLanguage(code: "en")
    /// Hear first which language it is. Only Whisper can.
    public static let auto = SpeechLanguage(code: "auto")

    /// A code in any common form (`fi`, `pt_BR`, `zh-TW`) or an English name (`Finnish`). Nil for a language no engine knows.
    /// Every kind of English is `en`: the rules and the engines' settings for it are the same.
    public init?(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if text == "auto" || text == "detect" { self = .auto; return }
        let parts = text.split(whereSeparator: { $0 == "-" || $0 == "_" }).map(String.init)
        guard let first = parts.first else { return nil }
        let base = Self.aliases[first] ?? first
        guard Self.known.contains(base) else {
            guard let named = Self.byName[text] else { return nil }
            self.init(code: named)
            return
        }
        switch base {
        case "en": self = .english
        case "zh":
            let traditional = parts.contains { ["hant", "tw", "hk", "mo"].contains($0) }
            self.init(code: traditional ? "zh-Hant" : "zh")
        default:
            let region = parts.dropFirst().first { $0.count == 2 }
            self.init(code: region.map { "\(base)-\($0.uppercased())" } ?? base)
        }
    }

    /// Of a transcript or a setting: absent, or a code that means nothing here, is English.
    public init(stored: String?) { self = stored.flatMap(SpeechLanguage.init) ?? .english }

    /// How a project or the settings keep it: English is the absence of a choice, so files stay as they were.
    public var stored: String? { isEnglish ? nil : code }

    /// Without a region: `pt` for `pt-BR`. What rules and Whisper go by.
    public var base: String { code.split(separator: "-").first.map(String.init) ?? code }
    public var isEnglish: Bool { code == "en" }
    public var isAuto: Bool { code == "auto" }
    /// Arabic, Hebrew and their like.
    public var isRightToLeft: Bool { ["ar", "he", "fa", "ur", "yi", "ps", "sd"].contains(base) }
    /// Japanese, Chinese, Thai and their like put no spaces between words.
    public var writesSpaces: Bool { !Self.unspaced.contains(base) }

    /// "Finnish", "Portuguese (Brazil)".
    public var name: String {
        if isAuto { return "Detect" }
        if code == "zh-Hant" { return "Chinese (Traditional)" }
        if code == "zh" { return "Chinese (Simplified)" }
        return Self.englishNames.localizedString(forIdentifier: code) ?? code
    }

    /// Every language to choose from, English first, then by name.
    public static let all: [SpeechLanguage] = [english]
        + (known.subtracting(["en"]).union(["zh-Hant"])).map(SpeechLanguage.init(code:)).sorted { $0.name < $1.name }

    /// Lowercase as this language writes it: Turkish I has no dot.
    public func lowercased(_ text: String) -> String {
        ["tr", "az", "lt"].contains(base) ? text.lowercased(with: Locale(identifier: base)) : text.lowercased()
    }

    // MARK: - Tables

    static let unspaced: Set<String> = ["ja", "zh", "yue", "th", "lo", "km", "my", "bo"]
    private static let englishNames = Locale(identifier: "en")
    /// Older codes, and codes for the same written language.
    private static let aliases = ["nb": "no", "iw": "he", "in": "id", "ji": "yi", "fil": "tl", "jv": "jw", "cmn": "zh"]
    private static let byName: [String: String] = {
        var out: [String: String] = [:]
        for code in known { if let name = englishNames.localizedString(forIdentifier: code) { out[name.lowercased()] = code } }
        // As Whisper names them.
        out["chinese"] = "zh"; out["norwegian"] = "no"; out["tagalog"] = "tl"; out["cantonese"] = "yue"; out["burmese"] = "my"
        out["myanmar"] = "my"; out["javanese"] = "jw"; out["punjabi"] = "pa"; out["pashto"] = "ps"; out["bengali"] = "bn"
        out["haitian creole"] = "ht"; out["faroese"] = "fo"; out["nynorsk"] = "nn"
        return out
    }()

    /// Whisper's languages, in the order of its model.
    public static let whisper = """
        en zh de es ru ko fr ja pt tr pl ca nl ar sv it id hi fi vi he uk el ms cs ro da hu ta no th ur hr bg lt la mi ml cy sk te fa lv bn sr \
        az sl kn et mk br eu is hy ne mn bs kk sq sw gl mr pa si km sn yo so af oc ka be tg sd gu am yi lo uz fo ht ps tk nn mt sa lb my bo tl \
        mg as tt haw ln ha ba jw su yue
        """.split(separator: " ").map(String.init)
    /// Apple's engine knows none that Whisper does not.
    private static let known = Set(whisper)
}

extension WordTranscript {
    /// The language the rules for its words go by. Transcripts from before there was a choice are English.
    public var spoken: SpeechLanguage { SpeechLanguage(stored: language) }
}
