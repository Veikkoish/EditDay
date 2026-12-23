import Foundation
import Testing
@testable import EditDayCore

/// Lines as speech recognition writes them. "|" is a one-second pause; words are otherwise 0.05 s apart.
@Suite struct RetakeDetectorTests {
    static func words(_ line: String) -> [Word] {
        var at = 0.0
        return line.split(separator: " ").compactMap { part in
            if part == "|" { at += 1; return nil }
            defer { at += 0.35 }
            return Word(text: String(part), start: at, end: at + 0.3)
        }
    }

    static func kept(_ line: String) -> String {
        let words = words(line)
        let dropped = Set(RetakeDetector.detect(words, options: RoughcutOptions()).flatMap { Array($0.droppedWords) })
        return words.indices.filter { !dropped.contains($0) }.map { words[$0].text }.joined(separator: " ")
    }

    @Test(arguments: [
        ("When you put electricity through the first. | When you put electricity through the first coil, it makes a field.",
         "When you put electricity through the first coil, it makes a field."),
        ("The hard part is the alignment, if the... | The hard part is the alignment. If the coils are apart, you lose half.",
         "The hard part is the alignment. If the coils are apart, you lose half."),
        // With a linked script the transcript takes the script's full stops.
        ("The hard part is the alignment. If the | The hard part is the alignment. If the coils are apart, you lose half.",
         "The hard part is the alignment. If the coils are apart, you lose half."),
        ("The hard part is the alignment. If the | hard part is the alignment, if the coils are apart, you lose half.",
         "the hard part is the alignment, if the coils are apart, you lose half."),
        ("The hard part is the alignment, if the | The hard part is the alignment. | coils are apart.",
         "The hard part is the alignment. | coils are apart."),
        ("The hard part is the alignment. If the | The hard part is the alignment. | coils are apart.",
         "The hard part is the alignment. | coils are apart."),
        // A false pause inside the repeat.
        ("When you put electricity through the first | When | you put electricity through the first coil, it makes a field.",
         "When | you put electricity through the first coil, it makes a field."),
        ("Inside there is a. | Inside there is a second coil.", "Inside there is a second coil."),
        ("It charges with the... | It charges with the. | It charges with the magnets.", "It charges with the magnets."),
        ("It gets hot. Um, the reason is. | The reason is that the coils are not lined up.",
         "It gets hot. The reason is that the coils are not lined up."),
        ("The reason is. | The reason is that the coils are not lined up.", "The reason is that the coils are not lined up."),
        ("They hate being empty. | They love being. | They love being somewhere in the middle.",
         "They hate being empty. | They love being somewhere in the middle."),
        ("we need to mak | we need to make a second coil here", "we need to make a second coil here"),
        ("it charges with the | it charges with a ring of magnets", "it charges with a ring of magnets"),
        ("It has two coils... | It has two coils of copper wire.", "It has two coils of copper wire."),
        // Restarts in the middle of a sentence, and run-on speech without punctuation.
        ("Then I opened the back of the | the back of the phone with a knife.", "Then I opened the back of the phone with a knife."),
        ("Then I took a knife and opened... | and opened the back of the phone.", "Then I took a knife and opened... | and opened the back of the phone."),
        ("it was hot app edits carry the digest they were | app edits carry the digest they were made against",
         "it was hot app edits carry the digest they were made against"),
        // The repeat stops too: said twice on purpose.
        ("And then you have to keep going | you have to keep going | until it works.",
         "And then you have to keep going | you have to keep going | until it works."),
    ]) func abandonedAttemptsAreDropped(line: String, wanted: String) {
        #expect(Self.kept(line) == wanted.replacingOccurrences(of: "| ", with: ""))
    }

    @Test(arguments: [
        "Never give up. | Never give up on your dreams.",
        "Do you know why? | Do you know why it works?",
        "It works. | It works. | And it is cheap.",
        "This is the best phone ever. | This is the best phone ever. | I mean it.",
        "Is this really the whole thing? | Is this really the whole thing or is there more?",
        "This phone has no port at all. And it has no buttons. | This phone has no port at all because it charges wirelessly.",
        "I tried the first coil. | I tried the second coil.",
        "The coils are five millimeters apart. The coils are five millimeters apart so it works.",
        "I tried it once | I tried it twice I did not try it two hundred thousand times",
        "one is for the left | one is for the right and that is all there is",
        "Here it is. | Here it is again.",
        "This is the best phone ever. I mean it. | This is the best phone ever. | Really.",
        "The human being. | The human being with a phone.",
        "Again and again and again we tried.",
        "Wait for it... | It works.",
    ]) func deliberateRepetitionIsKept(line: String) {
        #expect(Self.kept(line) == Self.words(line).map(\.text).joined(separator: " "))
    }
}
