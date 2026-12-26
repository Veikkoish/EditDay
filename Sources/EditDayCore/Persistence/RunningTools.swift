import Darwin
import Foundation
import Synchronization

/// The external tools this process has started (speech recognition, Blender). They would work on for nobody when it goes away.
public enum RunningTools {
    private static let running = Mutex<Set<pid_t>>([])
    private static let interrupts = Mutex<[any DispatchSourceSignal]>([])

    public static func add(_ process: Process) {
        let id = process.processIdentifier
        running.withLock { _ = $0.insert(id) }
        // It may have ended before it was added.
        if !process.isRunning { remove(process) }
    }

    public static func remove(_ process: Process) {
        let id = process.processIdentifier
        running.withLock { _ = $0.remove(id) }
    }

    static func contains(_ id: pid_t) -> Bool { running.withLock { $0.contains(id) } }

    /// Asks every one of them, and what they started, to stop. Call it right before exiting.
    public static func stopAll() {
        running.withLock { for id in $0 where id > 0 { for one in ProcessFamily.descendants(of: id) + [id] { kill(one, SIGTERM) } } }
    }

    /// For a command-line tool: Ctrl-C, `kill` or closing the terminal stops the tools too, then ends this process as usual.
    public static func stopOnInterrupt() {
        for code in [SIGINT, SIGTERM, SIGHUP] {
            var current = sigaction()
            sigaction(code, nil, &current)
            // A background job ignores Ctrl-C and one under `nohup` a closed terminal, and still should.
            if unsafeBitCast(current.__sigaction_u.__sa_handler, to: Int.self) == unsafeBitCast(SIG_IGN, to: Int.self) { continue }
            // A handler that does nothing, not SIG_IGN: started tools would inherit that.
            signal(code) { _ in }
            let source = DispatchSource.makeSignalSource(signal: code, queue: .global(qos: .userInteractive))
            source.setEventHandler {
                stopAll()
                signal(code, SIG_DFL)
                kill(getpid(), code)
            }
            source.resume()
            interrupts.withLock { $0.append(source) }
        }
    }
}
