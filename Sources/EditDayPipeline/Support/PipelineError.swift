import EditDayCore
import EditDayMedia
import EditDayServices
import Foundation

/// Errors surfaced by use cases. `fb` maps `exitCode` and prints `message`.
public enum PipelineError: Error, Equatable, Sendable {
    case store(StoreError)
    case media(MediaError)
    case mediaStore(MediaStoreError)
    case user(String)
    case noActiveProject
    case toolMissing(String)
    case speech(SpeechError)
    case usage(UsageError)

    /// 1 user error, 2 conflict/locked, 3 required tool missing.
    public var exitCode: Int32 {
        switch self {
        case .store(.conflict), .store(.locked): 2
        case .toolMissing: 3
        case .speech(.engineUnavailable), .speech(.modelMissing), .speech(.permissionDenied): 3
        default: 1
        }
    }

    public var message: String {
        switch self {
        case .store(let e): Self.describe(e)
        case .media(.unreadable(let path, let m)): "cannot read media \(path): \(m)"
        case .media(.noTracks(let path)): "no audio or video tracks in \(path)"
        case .media(.io(let path, let m)): "cannot read \(path): \(m)"
        case .mediaStore(.sourceMissing(let path)): "file not found: \(path)"
        case .mediaStore(.io(let path, let m)): "cannot import \(path): \(m)"
        case .user(let m): m
        case .noActiveProject: "no active project; run fb new or fb open"
        case .toolMissing(let t): "required tool missing: \(t)"
        case .speech(let e): Self.describe(e)
        case .usage(let e): Self.describe(e)
        }
    }

    static func describe(_ error: SpeechError) -> String {
        switch error {
        case .engineUnavailable(let e, let r): "speech engine \(e) unavailable: \(r)"
        case .modelMissing(let e, let p): "speech engine \(e): model missing at \(p)"
        case .permissionDenied(let e): "speech engine \(e): speech recognition permission denied (System Settings > Privacy & Security)"
        case .failed(let e, let m): "speech engine \(e) failed: \(m)"
        case .budgetExceeded(let s): "budget exceeded for \(s)"
        }
    }

    static func describe(_ error: UsageError) -> String {
        switch error {
        case .io(let p, let m): "usage ledger I/O error at \(p): \(m)"
        case .pricingUnreadable(let m): "pricing unreadable: \(m)"
        case .budgetExceeded(let service, let key, let limit, let spent, let est):
            "budget exceeded for \(service) (\(key)): limit $\(String(format: "%.2f", limit)), spent $\(String(format: "%.2f", spent)), this call ~$\(String(format: "%.3f", est)); raise budgets.\(key) in config.json"
        }
    }

    static func describe(_ error: StoreError) -> String {
        switch error {
        case .notFound(let p): "not found: \(p)"
        case .alreadyExists(let p): "already exists: \(p)"
        case .decode(let p, let m): "cannot decode \(p): \(m)"
        case .unsupportedSchemaVersion(let v): "unsupported schema version \(v)"
        case .conflict(let e, let f): "version conflict (expected \(e), found \(f)); retry"
        case .locked(let pid): "project is locked" + (pid.map { " by pid \($0)" } ?? "")
        case .io(let p, let m): "I/O error at \(p): \(m)"
        case .mutationFailed(let c, let m): "\(c) failed: \(m)"
        }
    }
}

/// Runs a body that throws untyped store errors and converts to `PipelineError`.
func wrapStore<T>(_ body: () throws(StoreError) -> T) throws(PipelineError) -> T {
    do { return try body() } catch { throw .store(error) }
}
