import EditDayCore
import Foundation
import ImageIO

struct LocalAgentTools: Sendable {
    let projectDir: URL
    let paths: EditDayPaths

    static let definitions: [(String, String, [String: String], [String])] = [
        ("status", "Project state, edit base and a page of transcript words. Read this before editing.", ["wordStart": "integer", "wordLimit": "integer"], []),
        ("suggestions", "Deterministic edit previews; never applies changes.", [:], []),
        ("transcribe", "Transcribe with local whisper only. May take several minutes.", ["source": "string"], []),
        ("roughcut", "Preview silence/retake cuts. Set apply=true to save the plan.", ["apply": "boolean", "version": "integer", "digest": "string"], []),
        ("captions", "Regenerate caption groups from the transcript.", [:], []),
        ("cut_words", "Remove inclusive transcript word indices; one undo step.", ["first": "integer", "last": "integer", "wordsDigest": "string"], ["first", "last", "wordsDigest"]),
        ("restore_words", "Restore inclusive transcript word indices; one undo step.", ["first": "integer", "last": "integer", "wordsDigest": "string"], ["first", "last", "wordsDigest"]),
        ("add_cutaway", "Copy a local photo/video onto a graphics or video lane (-1=V2).", ["file": "string", "time": "number", "lane": "integer"], ["file", "time"]),
        ("remove_cutaway", "Remove a cutaway by id.", ["id": "string"], ["id"]),
        ("overlay_fades", "Set picture fades in seconds: fadeIn/fadeOut 0–10, zero disables.", ["id": "string", "fades": "object"], ["id", "fades"]),
        ("overlay_transform", "Set a static overlay transform. Clear existing keyframes first.", ["id": "string", "transform": "object"], ["id", "transform"]),
        ("overlay_keyframes", "Replace transform keys. Each key has time (original overlay-local seconds), transform {x,y,scale,opacity}, interpolation (smooth, linear, hold). Empty array clears keys.", ["id": "string", "keys": "array"], ["id", "keys"]),
        ("video_audio", "Opt a V2+ clip into source sound, or silence it.", ["id": "string", "enabled": "boolean"], ["id", "enabled"]),
        ("text_card", "Add a text card. Presets: Title, Lower third, Big word, Subtitle, Quote, Stat, Name tag.", ["text": "string", "time": "number", "preset": "string"], ["text", "time"]),
        ("import_audio", "Copy a local audio file; optional referenceSource aligns a mic to a camera source.", ["file": "string", "referenceSource": "string"], ["file"]),
        ("audio_mix", "Replace the audio mix using the ProjectAudio JSON object from status.", ["mix": "object"], ["mix"]),
        ("frame", "Render a 540x960 edited frame and return its project-relative PNG path.", ["time": "number"], ["time"]),
        ("export", "Export and verify the current project locally; never publishes.", ["preview": "boolean", "platform": "string"], []),
        ("accept_suggestion", "Accept one current filler/pause removal preview; creative suggestions stay manual.", ["id": "string", "wordsDigest": "string"], ["id", "wordsDigest"]),
        ("undo", "Undo the last saved edit against the supplied version and digest.", [:], [])
    ]
    static let strict = Set(["cut_words", "restore_words", "add_cutaway", "remove_cutaway", "video_audio", "text_card", "import_audio", "audio_mix", "undo", "accept_suggestion", "overlay_transform", "overlay_fades", "overlay_keyframes"])
    static var names: Set<String> { Set(definitions.map { $0.0 }) }
    static var schemas: [JSONValue] {
        definitions.map { name, description, fields, required in
            var properties = fields.mapValues { JSONValue.object(["type": .string($0)]) }
            var required = required
            if strict.contains(name) {
                properties["version"] = ["type": "integer", "description": "Exact project version from status"]
                properties["digest"] = ["type": "string", "description": "Exact project digest from status"]
                required += ["version", "digest"]
            }
            return ["name": .string(name), "description": .string(description),
                    "inputSchema": ["type": "object", "properties": .object(properties),
                                    "required": .array(required.map(JSONValue.string)), "additionalProperties": false]]
        }
    }

    func call(_ name: String, arguments a: [String: JSONValue]) async throws(PipelineError) -> String {
        try validate(name, arguments: a)
        let activity = Self.strict.contains(name) || ["transcribe", "captions", "export"].contains(name)
            || (name == "roughcut" && a["apply"]?.boolValue == true) ? AgentActivity(tool: name) : nil
        try? activity?.save(directory: projectDir)
        defer { activity?.clear(directory: projectDir) }
        switch name {
        case "transcribe":
            return try encoded(await Transcribe(paths: paths).run(engine: "whisper", source: a["source"]?.stringValue, projectDir: projectDir))
        case "roughcut":
            let snapshot = try wrapStore { () throws(StoreError) in try ProjectStore(directory: projectDir).loadSnapshot() }
            let apply = a["apply"]?.boolValue == true
            let expected: EditBase
            if apply {
                guard let version = a["version"]?.intValue else { throw .user("Apply requires version and digest from the roughcut preview") }
                expected = EditBase(version: version, digest: try string(a, "digest"))
            } else { expected = EditBase(snapshot) }
            let plan = try await PlanRoughcut(paths: paths).run(dryRun: !apply, projectDir: projectDir, expected: expected)
            return try encoded(JSONValue.object(["plan": try json(plan), "version": .int(Int64(snapshot.version)), "digest": .string(snapshot.digest)]))
        case "captions": return try encoded(GenerateCaptions().run(projectDir: projectDir))
        case "suggestions": return try encoded(EditorSuggestions.preview(projectDir: projectDir))
        case "export":
            return try encoded(await RenderProject(paths: paths).run(preview: a["preview"]?.boolValue == true,
                projectDir: projectDir, platform: a["platform"]?.stringValue))
        default: break
        }
        let session = try await ProjectSession.open(projectDir, watch: false)
        let snapshot = await session.snapshot
        let content = await session.content
        if name == "status" {
            let start = max(0, a["wordStart"]?.intValue ?? 0)
            let limit = min(200, max(1, a["wordLimit"]?.intValue ?? 100))
            let words: [JSONValue] = content.transcript.dropFirst(start).prefix(limit).map { word in
                ["index": .int(Int64(word.index)), "text": .string(word.text), "kept": .bool(word.kept),
                 "start": word.outputStart.map(JSONValue.number) ?? .null, "end": word.outputEnd.map(JSONValue.number) ?? .null]
            }
            return try encoded(JSONValue.object(["version": .int(Int64(snapshot.version)), "digest": .string(snapshot.digest),
                "wordsDigest": content.wordsDigest.map(JSONValue.string) ?? .null, "title": .string(snapshot.project.title),
                "duration": .number(content.duration), "wordCount": .int(Int64(content.transcript.count)), "words": .array(words),
                "audioMix": try json(snapshot.project.audioMix ?? ProjectAudio()), "cutaways": try json(snapshot.project.cutaways)]))
        }
        if name == "frame" {
            let time = try number(a, "time")
            let image = try await StillFrame.image(content: content, atOutput: time)
            let relative = "derived/agent-frame.png"
            let url = projectDir.appendingPathComponent(relative)
            guard let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
                throw .user("Cannot create a still frame.")
            }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else { throw .user("Cannot write the still frame.") }
            return try encoded(JSONValue.object(["file": .string(url.path), "relative": .string(relative)]))
        }
        return try await edit(name, arguments: a, session: session, snapshot: snapshot, content: content)
    }

    func validate(_ name: String, arguments: [String: JSONValue]) throws(PipelineError) {
        guard let definition = Self.definitions.first(where: { $0.0 == name }) else { throw .user("Unknown tool.") }
        var fields = definition.2
        var required = definition.3
        if Self.strict.contains(name) { fields["version"] = "integer"; fields["digest"] = "string"; required += ["version", "digest"] }
        for key in required where arguments[key] == nil { throw .user("Missing argument: " + key) }
        for (key, value) in arguments {
            let valid: Bool
            switch fields[key] {
            case "string": valid = value.stringValue != nil
            case "integer": valid = value.intValue != nil
            case "number": valid = value.doubleValue?.isFinite == true
            case "boolean": valid = value.boolValue != nil
            case "object": valid = value.objectValue != nil
            case "array": valid = value.arrayValue != nil
            default: valid = false
            }
            guard valid else { throw .user("Invalid argument: " + key) }
        }
    }
    func string(_ a: [String: JSONValue], _ key: String) throws(PipelineError) -> String {
        guard let value = a[key]?.stringValue, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw .user("Missing " + key) }
        return value
    }
    func number(_ a: [String: JSONValue], _ key: String) throws(PipelineError) -> Double {
        guard let value = a[key]?.doubleValue, value.isFinite, value >= 0 else { throw .user("Invalid " + key) }
        return value
    }
    func encoded<T: Encodable>(_ value: T) throws(PipelineError) -> String {
        do { return String(decoding: try JSONEncoder().encode(value), as: UTF8.self) }
        catch { throw .user("Cannot encode tool result: " + error.localizedDescription) }
    }
    func json<T: Encodable>(_ value: T) throws(PipelineError) -> JSONValue {
        do { return try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(value)) }
        catch { throw .user("Cannot encode tool result: " + error.localizedDescription) }
    }
}
