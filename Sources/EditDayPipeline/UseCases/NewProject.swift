import EditDayCore
import EditDayGraphics
import Foundation

public struct NewProjectSummary: Codable, Sendable, Equatable {
    public var id: String
    public var title: String
    public var layout: String
    /// "9:16, 1080×1920, 30 fps".
    public var format: String
    public var path: String
    public var scriptCopied: Bool

    public var humanLines: [String] {
        ["created \(id) at \(path)", "title: \(title)  layout: \(layout)  format: \(format)", scriptCopied ? "script: script.md" : "script: none", "active project set"]
    }
}

public struct NewProject: Sendable {
    public var paths: EditDayPaths
    public static let validLayouts = ["ab-roll", "cutout"]

    public init(paths: EditDayPaths) { self.paths = paths }

    public func run(
        name: String, title: String? = nil, layout: String = "ab-roll", format: FormatEdit = FormatEdit(), scriptFile: URL? = nil,
        projectsDir: URL? = nil, style: String = "default",
        captionDefault: CaptionDefault? = nil, cameraGainDB: Double? = nil, language: SpeechLanguage? = nil
    ) throws(PipelineError) -> NewProjectSummary {
        guard Self.validLayouts.contains(layout) else {
            throw .user("unknown layout '\(layout)'; valid values: \(Self.validLayouts.joined(separator: ", "))")
        }
        let projectTitle = (title ?? name).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let folder = ProjectFolder.name(for: projectTitle) else { throw .user("invalid project name '\(projectTitle)'") }
        if let scriptFile, !FileManager.default.fileExists(atPath: scriptFile.path) {
            throw .user("script file not found: \(scriptFile.path)")
        }
        // The settings are only needed for the folder; without them a project starts in English.
        let config = projectsDir == nil ? try wrapStore { () throws(StoreError) in try Config.load(paths: paths) } : (try? Config.load(paths: paths)) ?? Config()
        let root = projectsDir ?? config.projectsURL(paths: paths)
        let dir = URL(fileURLWithPath: root.path, isDirectory: true).appendingPathComponent(folder, isDirectory: true)
        if FileManager.default.fileExists(atPath: dir.path) {
            throw .store(.alreadyExists(path: dir.path))
        }
        // Ids key publish state, so they stay unique even after the folder that first took one is renamed.
        let base = ProjectResolver.slugify(name) ?? UUID().uuidString.lowercased()
        let taken = Set(try ProjectLibrary.list(paths: paths, projectsDir: root).map(\.projectId))
        var slug = base
        var n = 2
        while taken.contains(slug) {
            slug = "\(base)-\(n)"
            n += 1
        }
        do { _ = try StyleLoader.load(name: style) } catch { throw .graphics(error) }
        var project = Project.new(id: slug, title: projectTitle, layout: LayoutKind(rawValue: layout))
        project.style = style
        project.language = (language ?? SpeechLanguage(stored: config.speechLanguage)).stored
        if let captionDefault {
            do { _ = try StyleLoader.load(name: captionDefault.preset) } catch { throw .graphics(error) }
            captionDefault.apply(to: &project)
        }
        if let cameraGainDB { CameraSoundDefault.apply(cameraGainDB, to: &project) }
        // The saved look is one for 9:16; its captions go to the same place in another shape.
        project.change(format, platforms: try ProjectSession.platforms())
        _ = try wrapStore { () throws(StoreError) in try ProjectStore.create(at: dir, project: project) }

        var copied = false
        do {
            if let scriptFile {
                try FileManager.default.copyItem(at: scriptFile, to: dir.appendingPathComponent("script.md"))
                copied = true
            }
            try Self.writeClaudeMD(title: projectTitle, to: dir)
        } catch let error as PipelineError {
            throw error
        } catch {
            throw .store(.io(path: dir.path, message: error.localizedDescription))
        }
        let abs = dir.standardizedFileURL.path
        _ = try wrapStore { () throws(StoreError) in try ActiveProject(path: abs).save(paths: paths) }
        return NewProjectSummary(id: slug, title: projectTitle, layout: layout, format: AgentEdits.line(project.format), path: abs, scriptCopied: copied)
    }

    static func writeClaudeMD(title: String, to dir: URL) throws {
        guard let url = Bundle.module.url(forResource: "project-CLAUDE", withExtension: "md") else {
            throw PipelineError.user("bundled project-CLAUDE.md template missing")
        }
        let template = try String(contentsOf: url, encoding: .utf8)
        try template.replacingOccurrences(of: "{{title}}", with: title)
            .write(to: dir.appendingPathComponent("CLAUDE.md"), atomically: true, encoding: .utf8)
    }
}
