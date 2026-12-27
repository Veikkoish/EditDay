import Foundation

/// Marked words (`captions.keywords`) and where they show. Pure.
///
/// A mark names a transcript word by its source start and its text at the time. The same start finds it again whatever the word was
/// corrected to; after a new transcription the same text close by does. Otherwise the mark waits, unused. In a caption whose text
/// was typed over, a mark goes to the shown word with its text, else to the one that stands for the heard word.
public enum CaptionKeywords {
    static let sameStart = 0.001
    static let tolerance = 0.25

    /// Transcript word → texts of the marks on it.
    static func located(_ keywords: [Captions.Keyword], in transcript: WordTranscript) -> [Int: [String]] {
        var out: [Int: [String]] = [:]
        for keyword in keywords {
            if let word = index(of: keyword, in: transcript) { out[word, default: []].append(keyword.text) }
        }
        return out
    }

    static func index(of keyword: Captions.Keyword, in transcript: WordTranscript) -> Int? {
        let words = transcript.words, wanted = keyword.source ?? transcript.source
        // As for corrections: an unknown source fits any.
        let near = words.indices.filter {
            let source = words[$0].source ?? transcript.source
            return abs(words[$0].start - keyword.start) <= tolerance && (source == wanted || source == nil || wanted == nil)
        }
        func nearest(_ ids: [Int]) -> Int? { ids.min { abs(words[$0].start - keyword.start) < abs(words[$1].start - keyword.start) } }
        let text = TextNormalizer.normalize(keyword.text)
        return nearest(near.filter { abs(words[$0].start - keyword.start) <= sameStart })
            ?? nearest(near.filter { TextNormalizer.normalize(words[$0].text) == text })
    }

    static func mark(_ caption: inout RenderTimeline.Caption, _ marks: [Int: [String]]) {
        guard !marks.isEmpty, let tokens = caption.tokens else { return }
        for word in Set(tokens.compactMap(\.word)) {
            for text in marks[word] ?? [] {
                if let i = place(of: text, on: word, in: tokens) { caption.tokens?[i].keyword = true }
            }
        }
    }

    private static func place(of text: String, on word: Int, in tokens: [RenderTimeline.Caption.Token]) -> Int? {
        let wanted = TextNormalizer.normalize(text)
        let own = tokens.firstIndex { $0.word == word }
        if let own, TextNormalizer.normalize(tokens[own].text) == wanted { return own }
        let same = tokens.indices.filter { TextNormalizer.normalize(tokens[$0].text) == wanted }
        return same.min { abs($0 - (own ?? 0)) < abs($1 - (own ?? 0)) } ?? own
    }

    /// Marks or unmarks `places` (indices into `CaptionWords.timed`) of a caption that is on the timeline. False when nothing in
    /// the project says which word it is.
    public static func set(_ on: Bool, places: Set<Int>, of caption: RenderTimeline.Caption, words: WordTranscript?, in project: inout Project) -> Bool {
        let shown = CaptionWords.timed(caption)
        guard places.allSatisfy(shown.indices.contains) else { return false }
        if caption.isManual {
            guard let i = project.captions.manual.firstIndex(where: { $0.id == caption.id }) else { return false }
            // Typed long ago: from now on its words have times of their own.
            project.captions.manual[i].tokens = shown.enumerated().map { n, word in
                .init(text: word.text, start: word.start, keyword: (places.contains(n) ? on : word.isKeyword) ? true : nil)
            }
            return true
        }
        guard let words else { return false }
        for place in places.sorted() where shown[place].isKeyword != on {
            if on {
                // A typed word hangs on the heard word before it, or the first one after.
                guard let heard = shown[...place].last(where: { $0.heard != nil })?.heard ?? shown.first(where: { $0.heard != nil })?.heard,
                      words.words.indices.contains(heard) else { return false }
                project.captions.keywords.append(anchor(heard, text: shown[place].text, in: words))
            } else {
                let tokens = shown.map { RenderTimeline.Caption.Token(text: $0.text, start: $0.start, word: $0.heard) }
                let here = Set(tokens.compactMap(\.word))
                project.captions.keywords.removeAll { keyword in
                    guard let word = index(of: keyword, in: words), here.contains(word) else { return false }
                    return self.place(of: keyword.text, on: word, in: tokens) == place
                }
            }
        }
        return true
    }

    /// Marks or unmarks transcript words. Marks on words that are cut stay, and show when the words come back.
    public static func set(_ on: Bool, words ids: [Int], in transcript: WordTranscript, project: inout Project) {
        let marked = located(project.captions.keywords, in: transcript), wanted = Set(ids)
        if on {
            project.captions.keywords += wanted.sorted().filter { id in
                marked[id]?.contains { TextNormalizer.normalize($0) == TextNormalizer.normalize(transcript.words[id].text) } != true
            }.map { anchor($0, text: transcript.words[$0].text, in: transcript) }
        } else {
            project.captions.keywords.removeAll { index(of: $0, in: transcript).map(wanted.contains) ?? false }
        }
    }

    /// Takes every mark off, those of moved captions too.
    public static func clear(_ project: inout Project) {
        project.captions.keywords = []
        for i in project.captions.manual.indices {
            project.captions.manual[i].tokens = project.captions.manual[i].tokens?.map { .init(text: $0.text, start: $0.start) }
        }
    }

    private static func anchor(_ word: Int, text: String, in transcript: WordTranscript) -> Captions.Keyword {
        Captions.Keyword(start: transcript.words[word].start, text: text,
                         source: transcript.words[word].source ?? transcript.source)
    }
}

extension CaptionKeywords {
    /// Transcript words that show in generated captions.
    public static func shownWords(_ timeline: RenderTimeline) -> [Int] { timeline.captions.flatMap { $0.tokens?.compactMap(\.word) ?? [] } }

    /// Texts of marks that show nowhere now: their word is cut, or was not heard in the present transcript.
    public static func unseen(in project: Project, words: WordTranscript, timeline: RenderTimeline) -> [String] {
        let shown = Set(shownWords(timeline))
        return project.captions.keywords.filter { keyword in index(of: keyword, in: words).map { !shown.contains($0) } ?? true }.map(\.text)
    }
}
