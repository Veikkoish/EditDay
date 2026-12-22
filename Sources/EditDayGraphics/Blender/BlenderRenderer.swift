import EditDayCore
import Foundation
import Synchronization

/// The installed Blender, run headless. Files are opened read-only in practice: no script saves over what it opened.
public struct BlenderRenderer: BlenderRendering {
    public let executable: URL?
    public let version: String?
    public var scriptsDigest: String { BlenderScripts.digest }

    public init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        executable = Self.locate(environment: environment)
        version = executable.flatMap(Self.version(of:))
    }

    public static func locate(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        let fm = FileManager.default
        if let custom = environment["EDITDAY_BLENDER"], !custom.isEmpty {
            return fm.isExecutableFile(atPath: custom) ? URL(fileURLWithPath: custom) : nil
        }
        let home = environment["HOME"] ?? NSHomeDirectory()
        for folder in ["/Applications", home + "/Applications"] {
            let path = folder + "/Blender.app/Contents/MacOS/Blender"
            if fm.isExecutableFile(atPath: path) { return URL(fileURLWithPath: path) }
        }
        return ProcessRunner.locate("blender", environment: environment)
    }

    /// From the app's Info.plist; asking Blender itself takes a second.
    static func version(of executable: URL) -> String? {
        let plist = executable.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Info.plist")
        let info = NSDictionary(contentsOf: plist)
        return info?["CFBundleShortVersionString"] as? String ?? "unknown"
    }

    public func run(_ script: BlenderScript, blend: URL?, job: [String: JSONValue], log: URL?,
                    onFrame: (@Sendable (Int, Double) -> Void)?) async throws(BlenderError) -> JSONValue {
        guard let executable else { throw .notInstalled }
        guard let folder = BlenderScripts.folder else { throw .script("the bundled scripts are missing") }
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("editday-blender-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: work) }
        let jobFile = work.appendingPathComponent("job.json"), result = work.appendingPathComponent("result.json")
        var job = job
        job["result"] = .string(result.path)
        do {
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
            try JSONEncoder().encode(job).write(to: jobFile)
        } catch { throw .script("cannot write the job: \(error.localizedDescription)") }

        // Order matters: the safety flags only cover what comes after them.
        var arguments = ["--background", "--factory-startup", "--disable-autoexec", "--python-exit-code", "1"]
        if let blend { arguments.append(blend.path) }
        arguments += ["--python", folder.appendingPathComponent(script.rawValue + ".py").path, "--", jobFile.path]
        let output = BlenderOutput(onFrame: onFrame)
        let status: Int32
        do { status = try await ProcessRunner.run(executable, arguments: arguments, logURL: log, onOutput: { output.read($0) }) } catch {
            throw .script(error.message)
        }
        if Task.isCancelled { throw .cancelled }
        guard status == 0, let data = try? Data(contentsOf: result), let value = try? JSONDecoder().decode(JSONValue.self, from: data) else {
            throw .script(output.reason ?? "\(script.rawValue) stopped with status \(status)" + (log.map { "; see \($0.path)" } ?? ""))
        }
        return value
    }
}

/// Reads Blender's log as it comes: progress lines, and the error to report if it stops.
final class BlenderOutput: Sendable {
    private struct State { var rest = Data(); var error: String? }
    private let state = Mutex(State())
    private let onFrame: (@Sendable (Int, Double) -> Void)?

    init(onFrame: (@Sendable (Int, Double) -> Void)?) { self.onFrame = onFrame }

    var reason: String? {
        state.withLock { s in s.error ?? Self.error(in: String(decoding: s.rest, as: UTF8.self)) }
    }

    func read(_ data: Data) {
        let frames = state.withLock { s -> [(Int, Double)] in
            s.rest.append(data)
            var found: [(Int, Double)] = []
            while let end = s.rest.firstIndex(of: 0x0A) {
                let line = String(decoding: s.rest[s.rest.startIndex..<end], as: UTF8.self)
                s.rest.removeSubrange(s.rest.startIndex...end)
                if let frame = Self.frame(line) { found.append(frame) } else if let error = Self.error(in: line) { s.error = error }
            }
            return found
        }
        for (frame, seconds) in frames { onFrame?(frame, seconds) }
    }

    static func frame(_ line: String) -> (Int, Double)? {
        let parts = line.split(separator: " ")
        guard parts.count == 4, parts[0] == "EDITDAY", parts[1] == "frame", let frame = Int(parts[2]), let seconds = Double(parts[3]) else { return nil }
        return (frame, seconds)
    }

    /// `EDITDAY error …` from the scripts, else a Python exception's last line.
    static func error(in line: String) -> String? {
        let line = line.trimmingCharacters(in: .whitespaces)
        if line.hasPrefix("EDITDAY error ") { return String(line.dropFirst(14)) }
        guard let colon = line.firstIndex(of: ":") else { return nil }
        let name = line[..<colon]
        guard !line.hasPrefix("Error: script failed"), name.hasSuffix("Error") || name.hasSuffix("Exception"), !name.contains(" ") else { return nil }
        return line
    }
}
