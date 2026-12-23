import EditDayCore
import EditDayGraphics
import EditDayMedia
import EditDayServices
import Foundation

/// Errors surfaced by use cases. `eday` maps `exitCode` and prints `message`.
public enum PipelineError: Error, Equatable, Sendable {
    case store(StoreError)
    case media(MediaError)
    case mediaStore(MediaStoreError)
    case user(String)
    /// A caption font family that is not installed.
    case unknownFont(String)
    case noActiveProject
    case toolMissing(String)
    case speech(SpeechError)
    case usage(UsageError)
    case audio(AudioDSPError)
    case render(RenderError)
    case graphics(GraphicsError)
    case motion(MotionError)
    case publish(PublishError)
    case blender(BlenderError)

    /// 1 user error, 2 conflict/locked (also: upload in flight or already published), 3 required tool missing,
    /// 4 remote or network failure while publishing (retryable).
    public var exitCode: Int32 {
        switch self {
        case .publish(let e): e.exitCode
        case .store(.conflict), .store(.locked), .store(.modifiedExternally): 2
        case .toolMissing, .motion(.unavailable), .blender(.notInstalled): 3
        case .speech(.engineUnavailable), .speech(.modelMissing), .speech(.permissionDenied): 3
        default: 1
        }
    }

    public var message: String {
        switch self {
        case .store(let e): Self.describe(e)
        case .media(.unreadable(let path, let m)): "cannot read media \(path): \(m)"
        case .media(.noTracks(let path)): "no audio or video tracks in \(path)"
        case .media(.noSound(let path)): "there is no sound in \(URL(fileURLWithPath: path).lastPathComponent)"
        case .media(.io(let path, let m)): "cannot read \(path): \(m)"
        case .mediaStore(.sourceMissing(let path)): "file not found: \(path)"
        case .mediaStore(.io(let path, let m)): "cannot import \(path): \(m)"
        case .user(let m): m
        case .unknownFont(let f): "font \"\(f)\" is not installed"
        case .noActiveProject: "no active project; run eday new or eday open"
        case .toolMissing(let t): "required tool missing: \(t)"
        case .speech(let e): Self.describe(e)
        case .usage(let e): Self.describe(e)
        case .audio(let e): Self.describe(e)
        case .render(let e): Self.describe(e)
        case .graphics(let e): "style error: \(e)"
        case .motion(let e): e.description
        case .publish(let e): e.message
        case .blender(let e): e.description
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

    static func describe(_ error: AudioDSPError) -> String {
        switch error {
        case .unreadable(let p, let m): "cannot read audio \(p): \(m)"
        case .noAudioTrack(let p): "no audio track in \(p)"
        case .unsupportedFormat(let p, let m): "unsupported audio format in \(p): \(m)"
        }
    }

    static func describe(_ error: RenderError) -> String {
        switch error {
        case .missingSource(let id): "render: source '\(id)' is not in the project"
        case .unreadableSource(let p, let m): "render: cannot open source \(p): \(m)"
        case .invalidTimeline(let m): "render: invalid timeline: \(m)"
        case .reader(let m): "render: decode failed: \(m)"
        case .writer(let p, let m): "render: cannot write \(p): \(m)"
        case .audioTooLong(let s): "render: audio too long to process (\(Int(s)) s)"
        case .cancelled: "render cancelled"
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
        case .decode(let p, let m): "cannot read \(p): \(m)"
        case .unsupportedSchemaVersion(let v): "unsupported schema version \(v)"
        case .conflict(let e, let f): "version conflict (expected \(e), found \(f)); retry"
        case .lockNotHeld(let p): "the project lock at \(p) was lost; nothing was changed, try again"
        case .modifiedExternally(let p): "\(p) changed on disk since it was loaded; reload and retry"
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
