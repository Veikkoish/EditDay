import EditDayCore
import Foundation

public struct SheetSummary: Codable, Sendable, Equatable {
    public var file: String
    public var render: String
    public var from: Double
    public var to: Double
    public var humanLines: [String] { [file] }
}

/// 4x4 contact sheet of a render, via ffmpeg. Without a render it first makes a quick preview render.
/// ffmpeg's stderr goes to `derived/logs/sheet.log` (no pipe to fill up); paths are passed as separate
/// process arguments, so spaces need no quoting.
public struct ContactSheet: Sendable {
    public var searchDirs: [String]
    public var paths: EditDayPaths
    public static let logFile = "derived/logs/sheet.log"

    public init(paths: EditDayPaths, searchDirs: [String] = Doctor.defaultSearchDirs()) {
        self.paths = paths; self.searchDirs = searchDirs
    }

    func locate(_ tool: String) -> URL? {
        searchDirs.map { URL(fileURLWithPath: $0).appendingPathComponent(tool) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// The most recently modified video in `renders/`.
    static func latestRender(projectDir: URL) -> URL? {
        let dir = projectDir.appendingPathComponent("renders", isDirectory: true)
        let urls = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return urls.filter { $0.pathExtension.lowercased() == "mp4" || $0.pathExtension.lowercased() == "mov" }
            .max { (TranscriptFiles.mtime($0) ?? .distantPast) < (TranscriptFiles.mtime($1) ?? .distantPast) }
    }

    public func run(from: Double, to: Double, render: URL? = nil, projectDir: URL) async throws(PipelineError) -> SheetSummary {
        guard from >= 0, to > from, to < 1e9 else { throw .user("sheet needs 0 <= from < to (seconds)") }
        guard let ffmpeg = locate("ffmpeg") else { throw .toolMissing("ffmpeg") }
        let file: URL
        if let render {
            file = render
        } else if let latest = Self.latestRender(projectDir: projectDir) {
            file = latest
        } else {
            let preview: RenderSummary
            do {
                preview = try await RenderProject(paths: paths).run(preview: true, projectDir: projectDir)
            } catch {
                throw .user("no render found and the preview render failed (\(error.message)); run eday render first")
            }
            file = projectDir.appendingPathComponent(preview.file)
        }
        guard FileManager.default.fileExists(atPath: file.path) else { throw .user("render not found: \(file.path)") }

        let log = projectDir.appendingPathComponent(Self.logFile)
        try? FileManager.default.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data().write(to: log)  // one sheet run per log
        var end = to
        if let ffprobe = locate("ffprobe"),
           let text = try? await Self.run(ffprobe, ["-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", file.path],
                                          log: log).out,
           let d = Double(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
            guard d > from else { throw .user("the video ends at \(Format.number(d, 1)) s, before \(Format.number(from)) s") }
            end = min(to, d)
        }
        let span = end - from
        let name = "sheet-\(Format.number(from))-\(Format.number(to)).png"
        let out = projectDir.appendingPathComponent("renders/\(name)")
        try? FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fps = String(format: "%.6f", 16 / span)
        let status = try await Self.run(ffmpeg, [
            "-y", "-v", "error", "-ss", String(from), "-t", String(span), "-i", file.path,
            "-vf", "fps=\(fps),scale=256:-1,tile=4x4", "-frames:v", "1", out.path,
        ], log: log).status
        guard status == 0, FileManager.default.fileExists(atPath: out.path) else {
            let tail = (try? String(contentsOf: log, encoding: .utf8))?.split(separator: "\n").last.map(String.init)
            throw .user("ffmpeg failed: \(tail ?? "exit \(status)") (see \(Self.logFile))")
        }
        return SheetSummary(
            file: RenderProject.display(out, projectDir: projectDir), render: RenderProject.display(file, projectDir: projectDir),
            from: from, to: to)
    }

    struct Result { var status: Int32; var out: String }

    /// Runs `tool` with `args` (each a separate argv entry). stderr is appended to `log`; stdout is collected
    /// through a temp file, so neither stream can block the child on a full pipe.
    static func run(_ tool: URL, _ args: [String], log: URL) async throws(PipelineError) -> Result {
        let fm = FileManager.default
        try? fm.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !fm.fileExists(atPath: log.path) { fm.createFile(atPath: log.path, contents: nil) }
        let outURL = fm.temporaryDirectory.appendingPathComponent("editday-sheet-\(UUID().uuidString).out")
        fm.createFile(atPath: outURL.path, contents: nil)
        defer { try? fm.removeItem(at: outURL) }
        let errHandle: FileHandle, outHandle: FileHandle
        do {
            errHandle = try FileHandle(forWritingTo: log)
            outHandle = try FileHandle(forWritingTo: outURL)
        } catch { throw .user("cannot open \(log.path): \(error.localizedDescription)") }
        defer { try? errHandle.close(); try? outHandle.close() }
        _ = try? errHandle.seekToEnd()
        errHandle.write(Data("$ \(tool.lastPathComponent) \(args.joined(separator: " "))\n".utf8))

        let process = Process()
        process.executableURL = tool
        process.arguments = args
        process.standardOutput = outHandle
        process.standardError = errHandle
        process.standardInput = FileHandle.nullDevice
        do {
            let status: Int32 = try await withCheckedThrowingContinuation { cont in
                process.terminationHandler = { cont.resume(returning: $0.terminationStatus) }
                do { try process.run() } catch { cont.resume(throwing: error) }
            }
            let out = (try? String(contentsOf: outURL, encoding: .utf8)) ?? ""
            return Result(status: status, out: out)
        } catch { throw .toolMissing(tool.lastPathComponent) }
    }
}
