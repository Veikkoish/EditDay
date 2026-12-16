import Foundation

/// Builds recognition/correction vocabulary from the script and `vocab.txt` files.
public enum VocabularyBuilder {
    /// Script terms first, then project `vocab.txt`, then global `vocab.txt`; de-duplicated
    /// case-insensitively (first spelling wins). Missing or unreadable vocab files are skipped.
    public static func build(script: ParsedScript?, projectVocab: URL?, globalVocab: URL?) -> Vocabulary {
        var terms: [String] = []
        var seen: Set<String> = []
        func add(_ list: [String]) {
            for term in list where seen.insert(term.lowercased()).inserted { terms.append(term) }
        }
        add(script?.terms ?? [])
        for url in [projectVocab, globalVocab].compactMap({ $0 }) {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            add(parseVocabFile(text))
        }
        return Vocabulary(terms: terms)
    }

    /// One term per line; blank lines and `#` comment lines ignored.
    public static func parseVocabFile(_ text: String) -> [String] {
        text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
    }
}
