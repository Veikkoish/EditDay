import Foundation

/// Lets the cancellation handler terminate a `Process` safely: cancel before launch prevents the launch race.
private final class ProcessBox: @unchecked Sendable {
    private let lock = NSLock()
    private let process: Process
    private var started = false
    private var cancelled = false

    init(_ process: Process) { self.process = process }

    func markStarted() {
        lock.lock(); defer { lock.unlock() }
        started = true
        if cancelled, process.isRunning { process.terminate() }
    }

    func cancel() {
        lock.lock(); defer { lock.unlock() }
        cancelled = true
        if started, process.isRunning { process.terminate() }
    }
}

/// Runs an external tool without touching our stdout: its stdout/stderr go to a log file (or /dev/null).
struct ProcessRunner: Sendable {
    struct Failure: Error, Sendable { let message: String }

    /// Runs `executable` with `arguments` and returns its exit status.
    /// `onOutput` also receives everything the tool prints, as it prints it.
    static func run(_ executable: URL, arguments: [String], logURL: URL?,
                    onOutput: (@Sendable (Data) -> Void)? = nil) async throws(Failure) -> Int32 {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice

        let log: FileHandle
        if let logURL {
            do {
                let fm = FileManager.default
                try fm.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                if !fm.fileExists(atPath: logURL.path) { fm.createFile(atPath: logURL.path, contents: nil) }
                log = try FileHandle(forWritingTo: logURL)
                try log.seekToEnd()
                let header = "\n# \(Date()) \(executable.path) \(arguments.joined(separator: " "))\n"
                try log.write(contentsOf: Data(header.utf8))
            } catch {
                throw Failure(message: "cannot open log \(logURL.path): \(error.localizedDescription)")
            }
        } else {
            log = FileHandle.nullDevice
        }
        defer { if logURL != nil { try? log.close() } }
        var pipe: Pipe?
        if let onOutput {
            let p = Pipe()
            p.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                guard !data.isEmpty else { handle.readabilityHandler = nil; return }
                try? log.write(contentsOf: data)
                onOutput(data)
            }
            pipe = p
        }
        process.standardOutput = pipe ?? log
        process.standardError = pipe ?? log

        let box = ProcessBox(process)
        let result: Result<Int32, Failure> = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                process.terminationHandler = { finished in
                    continuation.resume(returning: .success(finished.terminationStatus))
                }
                do {
                    try process.run()
                    box.markStarted()
                } catch {
                    process.terminationHandler = nil
                    continuation.resume(returning: .failure(Failure(message: error.localizedDescription)))
                }
            }
        } onCancel: {
            box.cancel()
        }
        if let reading = pipe?.fileHandleForReading {
            reading.readabilityHandler = nil
            // What the tool printed last. Only after it ran: an unlaunched tool leaves the pipe open for ever.
            if case .success = result, let onOutput, let rest = try? reading.readToEnd(), !rest.isEmpty {
                try? log.write(contentsOf: rest)
                onOutput(rest)
            }
        }
        return try result.get()
    }

    /// First executable named `name` on PATH, then in `extraDirectories`.
    static func locate(_ name: String, extraDirectories: [String] = ["/opt/homebrew/bin", "/usr/local/bin"],
                       environment: [String: String] = ProcessInfo.processInfo.environment) -> URL?
    {
        let pathDirs = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        let fm = FileManager.default
        for dir in pathDirs + extraDirectories where !dir.isEmpty {
            let candidate = URL(fileURLWithPath: dir).appendingPathComponent(name)
            if fm.isExecutableFile(atPath: candidate.path) { return candidate }
        }
        return nil
    }
}
