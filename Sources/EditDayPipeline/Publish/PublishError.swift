import EditDayServices
import Foundation

/// Failures of `eday publish` and the Publish tab. Messages never contain tokens, codes or session URIs.
public enum PublishError: Error, Equatable, Sendable {
    /// Setup, sign-in or validation problem (exit 1).
    case invalid(String)
    /// The saved sign-in no longer works (exit 1).
    case reconnect
    /// Another process is uploading this project (exit 2).
    case inProgress
    /// This project already has a finished upload (exit 2).
    case alreadyPublished(url: String)
    /// An interrupted upload turned out to be finished, with other settings than now requested (exit 2).
    case publishedDifferently(privacy: String, studioURL: String)
    /// An earlier upload left no session to check, so it may or may not have created a video (exit 2).
    case unknownOutcome
    /// YouTube or the network failed; running the command again is safe (exit 4).
    case remote(String)
    case cancelled
    /// An Instagram or TikTok sign-in no longer works (exit 1). Carries the message.
    case socialReconnect(String)
    /// This project was already posted or sent to the platform (exit 2). Carries the message.
    case socialPublished(String)
    /// An Instagram publish request may or may not have posted the Reel (exit 2). Carries the message.
    case socialUnknownOutcome(String)

    public var exitCode: Int32 {
        switch self {
        case .invalid, .reconnect, .socialReconnect: 1
        case .inProgress, .alreadyPublished, .publishedDifferently, .unknownOutcome, .socialPublished, .socialUnknownOutcome: 2
        case .remote, .cancelled: 4
        }
    }

    public var message: String {
        switch self {
        case .invalid(let m), .remote(let m), .socialReconnect(let m), .socialPublished(let m), .socialUnknownOutcome(let m): m
        case .reconnect: YouTubeError.reconnectMessage
        case .inProgress: "an export or upload of this project is already running; wait for it to finish"
        case .alreadyPublished(let url): "already published: \(url) (use --again to upload another copy)"
        case .publishedDifferently(let privacy, let studio): "an earlier upload of this project had already finished, with its old title, description and privacy. The video is \(privacy) on YouTube; nothing new was uploaded. Check or edit it at \(studio), or upload another copy with --again."
        case .unknownOutcome: "an earlier upload may have finished. Check YouTube Studio (https://studio.youtube.com); if the video is not there, upload with --again."
        case .cancelled: "upload cancelled; run it again to resume"
        }
    }

    public var needsReconnect: Bool {
        switch self {
        case .reconnect, .socialReconnect: true
        default: false
        }
    }

    static func from(_ error: YouTubeError) -> PublishError {
        switch error {
        case .reconnectRequired: .reconnect
        case .setup, .io, .stateMismatch, .timedOut: .invalid(error.message)
        case .cancelled: .cancelled
        default: .remote(error.message)
        }
    }
}
