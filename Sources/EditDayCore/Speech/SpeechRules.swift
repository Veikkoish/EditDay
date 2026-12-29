import Foundation

/// What is known about how a language is spoken. A language without an entry gets none of it rather than the English rules: "um" is a word
/// in German and Portuguese.
extension SpeechLanguage {
    /// Sounds made while thinking, never words, for suggestions that remove them. Normalized (`TextNormalizer`).
    public var fillers: Set<String> { Self.fillersByLanguage[base] ?? [] }

    /// Also those that are only skipped over when a new attempt at a sentence begins.
    var hesitations: Set<String> { isEnglish ? ["um", "uh", "erm", "er", "ah", "hmm", "mm", "uhm"] : fillers }

    /// Said again can be told from said twice on purpose. Two of the short pieces that Japanese, Chinese or Thai text is cut into come back
    /// in every other sentence, so there it cannot.
    var findsRetakes: Bool { writesSpaces }

    /// German writes every noun with a capital, so a capital says nothing about a name. Neither does it while the language is not known.
    var capitalsMarkNames: Bool { !["de", "lb", "auto"].contains(base) }

    private static let fillersByLanguage: [String: Set<String>] = [
        "en": ["um", "uh", "erm", "hmm"],
        "fi": ["öö", "ööö", "ööh", "öm", "ööm", "ää", "ääh", "hmm", "mmm"],
        "et": ["ee", "eee", "ää", "hmm", "mmm"],
        "sv": ["eh", "öh", "öhm", "ehm", "hmm", "mmm"],
        "no": ["eh", "øh", "øhm", "ehm", "hmm", "mmm"],
        "da": ["øh", "øhm", "øhh", "hmm", "mmm"],
        "de": ["äh", "ähm", "öh", "öhm", "hm", "hmm", "mmm"],
        "nl": ["uh", "uhm", "eh", "ehm", "euh", "hmm", "mmm"],
        "fr": ["euh", "euhm", "heu", "hmm", "mmm"],
        "es": ["ehm", "eeh", "eem", "hmm", "mmm"],
        "it": ["ehm", "uhm", "eeh", "hmm", "mmm"],
        "pt": ["hmm", "mmm", "ahn"],
        "pl": ["yyy", "eee", "yy", "ee", "hmm", "mmm"],
        "ru": ["ээ", "эээ", "эм", "ммм", "хм", "хмм"],
        "uk": ["ее", "еее", "ем", "ммм", "хм", "хмм"],
    ]
}
