import Foundation
import Testing
@testable import EditDayCore

/// Lines as speech recognition writes them. "|" is a one-second pause, "/" the 0.25 s speech recognition often leaves at a comma; words are otherwise 0.05 s apart.
@Suite struct RetakeDetectorTests {
    static func words(_ line: String) -> [Word] {
        var at = 0.0
        return line.split(separator: " ").compactMap { part in
            if part == "|" { at += 1; return nil }
            if part == "/" { at += 0.2; return nil }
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
        // Said again with a word or two more.
        ("That is why the back of the. | That is why the whole back of the phone gets warm.", "That is why the whole back of the phone gets warm."),
        // One word short, and written as one sentence.
        ("It works with a thin case because the field reaches about / It works with a thin case because the field reaches about 5mm.",
         "It works with a thin case because the field reaches about 5mm."),
        // All of the attempt again, so no list.
        ("I want to show you, / I want to show you how it works.", "I want to show you how it works."),
        ("The battery lasts, / the battery lasts two whole days.", "the battery lasts two whole days."),
        // A stutter in one of the two.
        ("It works with a thin case because the the field reaches about. | It works with a thin case because the field reaches about five millimeters.",
         "It works with a thin case because the field reaches about five millimeters."),
        // The speaker says so.
        ("That number is all it takes. To open a door. | Was that good? Let me do that again. | That number is all it takes to open a hotel door.",
         "That number is all it takes to open a hotel door."),
        ("It has no battery. The phone powers it. | Okay, take two. | The phone powers the chip.", "It has no battery. The phone powers the chip."),
        ("The chip is small. | Let me start over. | The chip is tiny. | Sorry, take two. | The chip is smaller than rice.",
         "The chip is smaller than rice."),
        ("The chip is small. It works. | The chip is hot. | Let me do that again. | The chip is warm.",
         "The chip is small. It works. | The chip is warm."),
        ("The chip is small. | Let's do that again. | The chip is tiny and cheap.", "The chip is tiny and cheap."),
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
        // Lists, said without a pause.
        "One coil is for charging the old phones, one coil is for charging the new phones, and one coil is for charging the watch.",
        "One coil is for charging the old phones, / one coil is for charging the new phones, / and one coil is for charging the watch.",
        // Said again for weight, and announced so.
        "This phone has no port at all. | Let me say that again. | This phone has no port at all.",
        "It has no battery inside. | One more time. | It has no battery inside. And it still works.",
        "This chip costs two cents. | Let me say that again. | This chip costs two whole cents.",
        "This phone has no port at all. | Let me say that again, okay. | This phone has no port at all.",
        // The remark is part of the story.
        "I put the chip in the oven. It melted. | So I have to start over. | I put the chip in the freezer.",
        "You tap the card on the lock. Nothing happens. | Try again. | You tap the card on the lock slowly and it opens.",
        "I drop the phone from one meter. It survives. | One more time. | I drop the phone from two meters. It breaks.",
        "You fold the paper in half. | And once more. | You fold the paper in half and press it.",
        // Too much would go that is not said again.
        "The chip is small. It has no battery. It gets its power from the phone. That is the clever part. | Let me do that again. | The chip is powered by the phone.",
        "The coil in the pad makes a magnetic. | The coil in the charging pad makes a changing magnetic field.",
        "The chip in the card has no battery. | The chip in the hotel card has no battery either.",
        "I bought this phone last year. | I bought this phone late last year, everyone laughed at me.",
        "I love the design, / I love the camera, / and I love the price.",
        "You plug it in and wait you plug it in and wait forever.",
        // A finished sentence, then more of it.
        "The coil in the pad makes a field. | The coil in the charging pad makes a field in the phone.",
        "For some it will be a close call, for some it will be the end of the whole story and for some it is new.",
        // No remark of its own, or nothing said again.
        "You tap the phone. If you do that again. | You tap the phone twice.",
        "You tap the phone. | You can do it one more time. | You tap the phone twice.",
        "It broke. | Let me start over. | A chip needs power.",
        // Said again with more words, but finished, short, a question, or without a pause.
        "The coil in the pad makes a field. | The coil in the charging pad makes a changing field.",
        "The phone gets warm. | The phone gets really warm in summer.",
        "Why does the phone get so warm? | Why does the back of the phone get so warm in summer?",
        "The coil in the pad makes a field. The coil in the charging pad makes a field in the phone.",
        "The coil in the pad needs power. | The coil in the phone needs a field.",
        "Wait for it... | It works.",
    ]) func deliberateRepetitionIsKept(line: String) {
        #expect(Self.kept(line) == Self.words(line).map(\.text).joined(separator: " "))
    }
}
