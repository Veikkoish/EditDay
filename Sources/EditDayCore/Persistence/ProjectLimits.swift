import Foundation

/// Times and track numbers no video can have. One bad number in `project.json` (a slip in a hand edit) would otherwise stop the app
/// each time it opens the project, because frame numbers and media times no longer fit their types.
enum ProjectLimits {
    /// About 115 days, in seconds.
    static let longest = 1e7
    private static let times: Set<String> = [
        "in", "out", "outputStart", "timelineEnd", "start", "end", "t", "manualRange", "motionRange", "mediaOffset",
        "sourceTime", "time", "freeze", "offset", "trimIn", "trimOut", "sourceDuration", "duration", "hold",
    ]
    /// The parts of a project that hold such numbers. Everything else (a template's own `values`, fields of a newer version or of
    /// another tool) may hold dates or any other number, whatever it is called.
    private static let parts: Set<String> = [
        "sources", "cuts", "cutaways", "captions", "audioMix", "transcript", "zoomKeyframes", "start", "end", "manualRange", "motionRange",
        "transformKeyframes", "camera", "highlights", "stabilize", "path", "seeds", "params", "cues", "manual", "overrides", "boundaries", "corrections",
        "ramp", "points", "tracks", "origin", "volumeKeyframes",
    ]

    /// Not part of the video, or unknown to this version: these may hold dates or anything else.
    private static let unread: Set<String> = ["publish", "music"]

    /// What is wrong with the first impossible number, e.g. `cuts[0].in is 1e+308`; nil when all are possible.
    static func problem(in json: JSONValue) -> String? {
        if let fps = json["format"]?["fps"]?.doubleValue, !(1...1000).contains(fps) { return "format.fps is \(fps)" }
        guard case .object(let fields) = json else { return nil }
        let known = fields.filter { Project.CodingKeys(stringValue: $0.key) != nil && !unread.contains($0.key) }
        return search(.object(known), path: "", isTime: false)
    }

    private static func search(_ value: JSONValue, path: String, isTime: Bool) -> String? {
        switch value {
        case .object(let fields):
            for key in fields.keys.sorted() {
                guard let field = fields[key] else { continue }
                // Below `cues` the keys are the names of the beats.
                if field.objectValue != nil || field.arrayValue != nil, !parts.contains(key), !path.hasSuffix(".cues") { continue }
                let name = path.isEmpty ? key : path + "." + key
                if key == "lane", let lane = field.doubleValue, !(abs(lane) <= 1000) { return "\(name) is \(lane)" }
                if let found = search(field, path: name, isTime: times.contains(key)) { return found }
            }
        case .array(let items):
            for (i, item) in items.enumerated() {
                if let found = search(item, path: "\(path)[\(i)]", isTime: isTime) { return found }
            }
        default:
            if isTime, let number = value.doubleValue, !(abs(number) <= longest) { return "\(path) is \(number)" }
        }
        return nil
    }
}
