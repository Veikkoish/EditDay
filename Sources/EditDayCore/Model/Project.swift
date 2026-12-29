import Foundation

/// `project.json` v1: the timeline contract. Unknown JSON fields are kept in `extras`.
public struct Project: Codable, Sendable, Equatable {
    /// The schema version this build writes.
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var id: String
    public var title: String
    /// Starts at 0; +1 on every write (conflict detection).
    public var version: Int
    public var layout: LayoutKind
    public var format: Format
    public var style: String
    public var sources: [Source]
    /// Language to transcribe in (`SpeechLanguage.stored`): a code or `auto`. Nil = English. What was heard is in the transcript.
    public var language: String?
    public var transcript: Transcript?
    /// The matched script, if any.
    public var script: ScriptLink?
    public var cuts: [Cut]
    /// Optional end of the sequence, including empty space after the last picture.
    public var timelineEnd: Double?
    /// True once every picture was deleted on purpose: an empty `cuts` then stays empty instead of meaning "the whole talent source".
    public var timelineCleared: Bool?
    public var captions: Captions
    public var cutaways: [Cutaway]
    /// nil = key absent; `.null` = explicit null.
    public var compositionSections: [CompositionSection]?
    public var background: JSONValue?
    public var audioMix: ProjectAudio?
    /// Colour grade of the whole video, over each clip's own.
    public var grade: ColorAdjust?
    public var music: JSONValue?
    /// Suggestions the user does not want to see again (`EditorSuggestion.key`).
    public var dismissedSuggestions: [String]?
    /// The frame that stands for the video before it plays.
    public var cover: VideoCover?
    public var publish: [String: JSONValue]
    public var extras: [String: JSONValue]

    public init(
        schemaVersion: Int = Project.currentSchemaVersion, id: String, title: String, version: Int = 0,
        layout: LayoutKind = .abRoll, format: Format = .vertical1080, style: String = "default",
        sources: [Source] = [], transcript: Transcript? = nil, script: ScriptLink? = nil, cuts: [Cut] = [],
        captions: Captions = Captions(), cutaways: [Cutaway] = [], background: JSONValue? = nil,
        compositionSections: [CompositionSection]? = nil, music: JSONValue? = nil, publish: [String: JSONValue] = [:], extras: [String: JSONValue] = [:]
    ) {
        self.schemaVersion = schemaVersion; self.id = id; self.title = title; self.version = version
        self.layout = layout; self.format = format; self.style = style; self.sources = sources
        self.transcript = transcript; self.script = script; self.cuts = cuts; self.captions = captions
        self.compositionSections = compositionSections
        self.cutaways = cutaways; self.background = background; self.music = music
        self.publish = publish; self.extras = extras
    }

    /// A fresh version-0 project with defaults (1080×1920@30, style `default`, captions `auto`).
    public static func new(id: String, title: String, layout: LayoutKind = .abRoll) -> Project {
        Project(id: id, title: title, layout: layout)
    }

    enum CodingKeys: String, ExtrasCodingKeys {
        case schemaVersion, id, title, version, layout, format, style, sources, transcript, script, cuts, timelineEnd, timelineCleared
        case captions, cutaways, compositionSections, background, music, audioMix, publish, grade, dismissedSuggestions, language, cover
    }

    /// All JSON keys the model knows (used by the schema sync test).
    public static var knownKeys: [String] { CodingKeys.allCases.map(\.rawValue) }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        version = try c.decode(Int.self, forKey: .version)
        layout = try c.decode(LayoutKind.self, forKey: .layout)
        format = try c.decode(Format.self, forKey: .format)
        style = try c.decodeIfPresent(String.self, forKey: .style) ?? "default"
        sources = try c.decodeIfPresent([Source].self, forKey: .sources) ?? []
        transcript = try c.decodeIfPresent(Transcript.self, forKey: .transcript)
        language = try c.decodeIfPresent(String.self, forKey: .language)
        script = try c.decodeIfPresent(ScriptLink.self, forKey: .script)
        cuts = try c.decodeIfPresent([Cut].self, forKey: .cuts) ?? []
        timelineEnd = try c.decodeIfPresent(Double.self, forKey: .timelineEnd)
        timelineCleared = try c.decodeIfPresent(Bool.self, forKey: .timelineCleared)
        captions = try c.decodeIfPresent(Captions.self, forKey: .captions) ?? Captions()
        cutaways = try c.decodeIfPresent([Cutaway].self, forKey: .cutaways) ?? []
        compositionSections = try c.decodeIfPresent([CompositionSection].self, forKey: .compositionSections)
        background = try c.decodeJSONIfPresent(forKey: .background)
        audioMix = try c.decodeIfPresent(ProjectAudio.self, forKey: .audioMix)
        grade = try c.decodeIfPresent(ColorAdjust.self, forKey: .grade)
        music = try c.decodeJSONIfPresent(forKey: .music)
        dismissedSuggestions = try c.decodeIfPresent([String].self, forKey: .dismissedSuggestions)
        cover = try c.decodeIfPresent(VideoCover.self, forKey: .cover)
        publish = try c.decodeIfPresent([String: JSONValue].self, forKey: .publish) ?? [:]
        extras = try decoder.decodeExtras(excluding: CodingKeys.knownNames)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(schemaVersion, forKey: .schemaVersion)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(version, forKey: .version)
        try c.encode(layout, forKey: .layout)
        try c.encode(format, forKey: .format)
        try c.encode(style, forKey: .style)
        try c.encode(sources, forKey: .sources)
        try c.encodeIfPresent(transcript, forKey: .transcript)
        try c.encodeIfPresent(language, forKey: .language)
        try c.encodeIfPresent(script, forKey: .script)
        try c.encode(cuts, forKey: .cuts)
        try c.encodeIfPresent(timelineEnd, forKey: .timelineEnd)
        try c.encodeIfPresent(timelineCleared, forKey: .timelineCleared)
        try c.encode(captions, forKey: .captions)
        try c.encodeIfPresent(compositionSections, forKey: .compositionSections)
        try c.encode(cutaways, forKey: .cutaways)
        try c.encodeIfPresent(background, forKey: .background)
        try c.encodeIfPresent(audioMix, forKey: .audioMix)
        try c.encodeIfPresent(music, forKey: .music)
        try c.encodeIfPresent(grade, forKey: .grade)
        try c.encodeIfPresent(dismissedSuggestions, forKey: .dismissedSuggestions)
        try c.encodeIfPresent(cover, forKey: .cover)
        try c.encode(publish, forKey: .publish)
        try encoder.encodeExtras(extras, excluding: CodingKeys.knownNames)
    }
}
