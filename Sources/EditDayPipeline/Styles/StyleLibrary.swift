import EditDayCore
import EditDayMedia
import Foundation

/// The user's creator styles, one JSON file each in `$EDITDAY_HOME/styles/`. They belong to no project.
public struct StyleLibrary: Sendable {
    public let folder: URL
    let paths: EditDayPaths

    public init(paths: EditDayPaths = EditDayPaths()) {
        self.paths = paths
        folder = paths.home.appendingPathComponent("styles", isDirectory: true)
    }

    // MARK: - Reading

    /// By name, and what is wrong with files that cannot be read.
    public func list() -> (styles: [CreatorStyle], problems: [String]) {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        var styles: [CreatorStyle] = [], problems: [String] = []
        for file in files.filter({ $0.pathExtension == "json" }).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            do throws(PipelineError) { styles.append(try Self.read(file)) } catch { problems.append(error.message) }
        }
        return (styles, problems)
    }

    public func style(named name: String) throws(PipelineError) -> CreatorStyle {
        let (styles, problems) = list(), id = CreatorStyle.slug(name)
        if let style = styles.first(where: { $0.id == id }) { return style }
        if let problem = problems.first(where: { $0.contains("styles/\(id).json") }) { throw .user(problem) }
        guard !styles.isEmpty else { throw .user(problems.first ?? "There are no styles yet. Save one from a finished video with eday style save <name>.") }
        throw .user("No style \"\(name)\". Styles: \(styles.map(\.name).joined(separator: ", ")).")
    }

    private static func read(_ file: URL) throws(PipelineError) -> CreatorStyle {
        do { return try JSONDecoder().decode(CreatorStyle.self, from: Data(contentsOf: file)) } catch {
            throw .user("The style in styles/\(file.lastPathComponent) cannot be read: \(ReadableDecoding.message(error)).")
        }
    }

    // MARK: - Writing

    /// One the user already has is replaced only when asked to. `project`: the folder of the video it was read from, for files
    /// its color needs.
    public func save(_ style: CreatorStyle, replacing: Bool = false, from project: URL? = nil) throws(PipelineError) {
        guard !style.id.isEmpty else { throw .user("Give the style a name.") }
        guard style.name.utf8.count <= 120 else { throw .user("That name is too long.") }
        guard !style.parts.known.isEmpty else { throw .user("This video shows nothing yet that a style could keep.") }
        let file = file(style.id)
        if !replacing, FileManager.default.fileExists(atPath: file.path) { throw .user("You already have a style named \"\(style.name)\".") }
        if let project, let grade = style.parts.color { try Self.carryFiles(of: grade, from: project, to: folder) }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try encoder.encode(style).write(to: file, options: .atomic)
        } catch { throw .user("Could not save the style: \(error.localizedDescription)") }
    }

    /// Projects that were edited in it keep how they look.
    public func remove(named name: String) throws(PipelineError) -> CreatorStyle {
        let style = try style(named: name)
        do { try FileManager.default.removeItem(at: file(style.id)) } catch { throw .user("Could not delete the style: \(error.localizedDescription)") }
        if (try? Config.load(paths: paths))?.defaultStyle == style.id { try setDefault(nil) }
        return style
    }

    private func file(_ id: String) -> URL { folder.appendingPathComponent(id + ".json") }

    // MARK: - "My style"

    /// The one chosen, else the only one; nil when that is not clear.
    public var defaultStyle: CreatorStyle? {
        let styles = list().styles, chosen = (try? Config.load(paths: paths))?.defaultStyle
        return styles.first { $0.id == chosen } ?? (styles.count == 1 ? styles.first : nil)
    }

    /// The named one, else "my style".
    public func style(orDefault name: String?) throws(PipelineError) -> CreatorStyle {
        if let name { return try style(named: name) }
        if let style = defaultStyle { return style }
        let (styles, problems) = list()
        guard !styles.isEmpty else { throw .user(problems.first ?? "There are no styles yet. Save one from a finished video with eday style save <name>.") }
        throw .user("Which style? \(styles.map(\.name).joined(separator: ", ")). Choose the usual one with eday style default <name>.")
    }

    public func setDefault(_ style: CreatorStyle?) throws(PipelineError) {
        try wrapStore { () throws(StoreError) in
            var config = try Config.load(paths: paths)
            guard config.defaultStyle != style?.id else { return }
            config.defaultStyle = style?.id
            try config.save(paths: paths)
        }
    }

    // MARK: - From a finished video

    /// The rules of the video at `projectDir`, not saved yet. Changes nothing there.
    public func read(from projectDir: URL, named name: String) throws(PipelineError) -> CreatorStyle {
        let inputs = try RenderInputs.load(projectDir: projectDir), project = inputs.project
        guard !inputs.timeline.segments.isEmpty else { throw .user("There is nothing on the timeline to take a style from.") }
        var silences: [String: [ClosedRange<Double>]] = [:]
        for source in Set(TimelineBuilder.effectiveCuts(project).map(\.source)) {
            // Only what was heard before: this is quick, and word times alone will do.
            silences[source] = try? SilenceDetector.detect(wav: projectDir.appendingPathComponent("derived/audio/\(source).wav"))
        }
        var captions: CaptionDefault?
        if !inputs.timeline.shownCaptions.isEmpty {
            var look = inputs.style
            look.centerY = inputs.zones.vertical.height(look.centerY, from: inputs.zones)
            look.language = nil
            captions = CaptionDefault(preset: project.style, style: look)
        }
        return CreatorStyle(name: name.trimmingCharacters(in: .whitespacesAndNewlines), parts: StyleReader.parts(
            of: project, timeline: inputs.timeline, words: inputs.words, silences: silences, captions: captions))
    }

    /// Files a grade needs beside its numbers, from the project or style folder `root` to `other`: its LUTs, with `folder` as the root of
    /// saved styles.
    static func carryFiles(of grade: ColorAdjust, from root: URL, to other: URL) throws(PipelineError) {
        try LUTFiles.carry(grade, from: root, to: other)
    }
}
