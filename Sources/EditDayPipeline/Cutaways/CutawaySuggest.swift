import EditDayCore
import Foundation

public struct CutawaySuggestion: Codable, Sendable, Equatable {
    public var startWord: Int
    public var endWord: Int
    public var text: String
    /// `broll: <marker>` or `inbox: <file name>`.
    public var reason: String
    /// Project-relative (inbox) or absolute (footage) path; nil when nothing local matched.
    public var asset: String?
    public var kind: String?
    /// Start offset in a footage file, for `--in`.
    public var assetIn: Double?
}

public struct CutawaySuggestSummary: Codable, Sendable, Equatable {
    public var suggestions: [CutawaySuggestion]
    public var notes: [String]

    public var humanLines: [String] {
        var lines = notes
        if suggestions.isEmpty { lines.append("no suggestions (no [broll: …] markers matched and no inbox names occur in the transcript)") }
        for s in suggestions {
            var line = "words \(s.startWord)–\(s.endWord) \"\(s.text.prefix(48))\"  \(s.reason.prefix(60))"
            if let asset = s.asset {
                line += "\n  eday cutaway add --start-word \(s.startWord) --end-word \(s.endWord) --asset \(Self.quoted(asset))"
                if let kind = s.kind { line += " --kind \(kind)" }
                if let t = s.assetIn { line += " --in \(Format.number(t, 1))" }
            } else {
                line += "\n  no local asset; try eday assets search"
            }
            lines += line.components(separatedBy: "\n")
        }
        return lines
    }

    static func quoted(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

/// `eday cutaways suggest`: word ranges from the script's `[broll: …]` markers (with local footage hits) and from
/// inbox file names spoken in the transcript. Read-only.
public struct CutawaySuggest: Sendable {
    static let targetSeconds = 2.5
    private let footage: any FootageSearching

    public init(footage: any FootageSearching) { self.footage = footage }
    public init(paths: EditDayPaths) { self.footage = FootageIndex(paths: paths) }

    public func run(projectDir: URL) async throws(PipelineError) -> CutawaySuggestSummary {
        let store = ProjectStore(directory: projectDir)
        let project = try wrapStore { () throws(StoreError) in try store.load() }
        _ = try CutawayEdit.words(projectDir: projectDir)  // "no transcript" error
        let words = try SessionContent.load(project: project, projectDir: projectDir).transcript.filter(\.kept)
        var tokens: [(token: String, word: Int)] = []
        for w in words {
            for t in TextNormalizer.tokens(w.text) { tokens.append((t, w.index)) }
        }
        var out: [CutawaySuggestion] = []
        var notes: [String] = []

        if let path = project.script?.path, let script = TranscriptFiles.parseScript(projectDir: projectDir, path: path) {
            var footageFailed = false
            for marker in script.brollMarkers {
                guard script.paragraphs.indices.contains(marker.paragraphIndex),
                      let start = Self.locate(paragraph: script.paragraphs[marker.paragraphIndex], in: tokens) else {
                    notes.append("[broll: \(marker.text.prefix(60))] not found in the transcript")
                    continue
                }
                var hit: BrollHit?
                if !footageFailed {
                    do { hit = try await footage.search(marker.text, limit: 1).first } catch {
                        footageFailed = true
                        notes.append("footage search unavailable: \(error.message)")
                    }
                }
                out.append(Self.suggestion(
                    start: start, words: words, reason: "broll: \(marker.text)",
                    asset: hit?.path, kind: hit == nil ? nil : "video", assetIn: hit?.start))
            }
        }

        var unmatched: [String] = []
        for name in Self.inboxFiles(projectDir: projectDir) {
            let relative = "assets/inbox/\(name)"
            guard !project.cutaways.contains(where: { $0.asset == relative }),
                  let kind = try? CutawayEdit.kind(of: URL(fileURLWithPath: name), explicit: nil) else { continue }
            let nameTokens = Set(TextNormalizer.tokens(Self.spaced(name)).filter { $0.count >= 4 && !Self.ignored.contains($0) })
            guard let match = tokens.first(where: { nameTokens.contains($0.token) }) else {
                unmatched.append(name)
                continue
            }
            out.append(Self.suggestion(start: match.word, words: words, reason: "inbox: \(name)",
                                       asset: relative, kind: kind, assetIn: nil))
        }
        if !unmatched.isEmpty {
            notes.append("inbox files without a match: \(unmatched.prefix(8).joined(separator: ", ")) (pick a range with eday transcript)")
        }
        return CutawaySuggestSummary(suggestions: out.sorted { $0.startWord < $1.startWord }, notes: notes)
    }

    static let ignored: Set<String> = ["screenshot", "screen", "shot", "image", "photo", "video", "recording", "copy", "final"]

    static func spaced(_ name: String) -> String {
        let stem = (name as NSString).deletingPathExtension
        return String(stem.map { $0.isLetter ? $0 : " " })
    }

    static func inboxFiles(projectDir: URL) -> [String] {
        let dir = projectDir.appendingPathComponent("assets/inbox", isDirectory: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.filter { !$0.hasPrefix(".") && !$0.hasSuffix(".source.json") }.sorted()
    }

    /// Word index where `paragraph` starts: the window that best matches its first tokens. The last of equally
    /// good windows wins, because a retake comes after the take it replaces.
    static func locate(paragraph: String, in tokens: [(token: String, word: Int)]) -> Int? {
        let head = Array(TextNormalizer.tokens(paragraph).prefix(8))
        guard !head.isEmpty, !tokens.isEmpty else { return nil }
        var best = (score: 0, index: -1)
        for s in tokens.indices {
            let window = tokens[s..<min(s + head.count, tokens.count)]
            let score = zip(window, head).reduce(0) { $0 + ($1.0.token == $1.1 ? 1 : 0) }
            if score > 0, score >= best.score { best = (score, s) }
        }
        guard best.index >= 0, best.score >= (head.count + 1) / 2 else { return nil }
        return tokens[best.index].word
    }

    /// `words` are the kept words; `start` is the `words.json` index of one of them. The length is measured in
    /// output time, so cut material between two kept words does not count.
    static func suggestion(start: Int, words: [TranscriptWord], reason: String, asset: String?, kind: String?,
                           assetIn: Double?) -> CutawaySuggestion {
        let first = words.firstIndex { $0.index == start } ?? words.startIndex
        var last = first
        let from = words[first].outputStart ?? 0
        while last + 1 < words.count, (words[last].outputEnd ?? 0) - from < targetSeconds { last += 1 }
        return CutawaySuggestion(
            startWord: start, endWord: words[last].index, text: words[first...last].map(\.text).joined(separator: " "),
            reason: reason, asset: asset, kind: kind, assetIn: assetIn)
    }
}
