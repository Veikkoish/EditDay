import EditDayCore
import Foundation

/// `--prompt` text. Whisper goes on in the style of its prompt: a bare list of words gives a transcript without full stops, and full sentences
/// give one with them, also on recordings where it would leave them out by itself. So the prompt has to be in the language that is spoken.
enum WhisperPrompt {
    /// Nil: nothing to say in this language that helps.
    static func text(for vocabulary: Vocabulary, language: SpeechLanguage) -> String? {
        var seen = Set<String>()
        let terms = vocabulary.terms.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty && seen.insert($0).inserted }
        guard let words = sentences[language.code] ?? sentences[language.base] else {
            return terms.isEmpty ? nil : terms.joined(separator: ", ") + "."
        }
        let list = terms.joined(separator: language.writesSpaces ? ", " : "、")
        let topic = terms.isEmpty ? words.plain : words.about.replacingOccurrences(of: "%", with: list)
        return [words.hello, topic, words.start].joined(separator: language.writesSpaces ? " " : "")
    }

    /// Languages it is known to be right in. The others go without.
    private static let sentences: [String: (hello: String, plain: String, about: String, start: String)] = [
        "en": ("Hello.", "This is my new video.", "This video is about %.", "Let's start."),
        "fi": ("Hei.", "Tämä on uusi videoni.", "Tämän videon aiheet: %.", "Aloitetaan."),
        "sv": ("Hej.", "Det här är min nya video.", "Den här videon handlar om %.", "Nu börjar vi."),
        "no": ("Hei.", "Dette er den nye videoen min.", "Denne videoen handler om %.", "La oss begynne."),
        "da": ("Hej.", "Det her er min nye video.", "Denne video handler om %.", "Lad os begynde."),
        "et": ("Tere.", "See on minu uus video.", "Selle video teemad: %.", "Alustame."),
        "de": ("Hallo.", "Das ist mein neues Video.", "In diesem Video geht es um %.", "Fangen wir an."),
        "nl": ("Hallo.", "Dit is mijn nieuwe video.", "Deze video gaat over %.", "Laten we beginnen."),
        "fr": ("Bonjour.", "Voici ma nouvelle vidéo.", "Cette vidéo parle de %.", "C'est parti."),
        "es": ("Hola.", "Este es mi nuevo vídeo.", "Este vídeo trata sobre %.", "Empecemos."),
        "it": ("Ciao.", "Questo è il mio nuovo video.", "Questo video parla di %.", "Cominciamo."),
        "pt": ("Olá.", "Este é o meu novo vídeo.", "Este vídeo é sobre %.", "Vamos começar."),
        "pl": ("Cześć.", "To jest mój nowy film.", "Tematy tego filmu: %.", "Zaczynajmy."),
        "ru": ("Привет.", "Это моё новое видео.", "Темы этого видео: %.", "Начнём."),
        "uk": ("Привіт.", "Це моє нове відео.", "Теми цього відео: %.", "Почнімо."),
        "tr": ("Merhaba.", "Bu benim yeni videom.", "Bu videonun konuları: %.", "Başlayalım."),
        "ja": ("こんにちは。", "これは新しい動画です。", "この動画のテーマは%です。", "始めましょう。"),
        "zh": ("你好。", "这是我的新视频。", "这个视频讲的是%。", "我们开始吧。"),
        "zh-Hant": ("你好。", "這是我的新影片。", "這部影片講的是%。", "我們開始吧。"),
        "ko": ("안녕하세요.", "제 새 영상입니다.", "이 영상의 주제는 %입니다.", "시작하겠습니다."),
        "ar": ("مرحبا.", "هذا فيديو جديد.", "موضوعات هذا الفيديو: %.", "هيا نبدأ."),
        "he": ("שלום.", "זה הסרטון החדש שלי.", "נושאי הסרטון: %.", "בואו נתחיל."),
    ]
}
