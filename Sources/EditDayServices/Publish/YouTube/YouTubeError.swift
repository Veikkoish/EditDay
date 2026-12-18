import Foundation

/// Errors of the YouTube client. No case ever carries a token, code, verifier or session URI.
public enum YouTubeError: Error, Equatable, Sendable {
    case setup(String)
    case reconnectRequired
    case network(Int)
    case http(status: Int)
    case quotaExceeded
    case uploadLimitExceeded
    case sessionExpired
    case badResponse(String)
    case stateMismatch
    case timedOut
    case cancelled
    case io(String)

    public static let reconnectMessage = "Reconnect YouTube. While the Google OAuth consent screen is in Testing, sign-ins expire after about 7 days."

    public var message: String {
        switch self {
        case .setup(let m): m
        case .reconnectRequired: Self.reconnectMessage
        case .network(let code): "YouTube: network error \(code)"
        case .http(let status): "YouTube: request failed (HTTP \(status))"
        case .quotaExceeded: "YouTube: the daily API quota of this Google Cloud project is used up. Try again after midnight Pacific time."
        case .uploadLimitExceeded: "YouTube: this channel has reached its upload limit. Try again later."
        case .sessionExpired: "YouTube: the upload session expired. Run the upload again."
        case .badResponse(let what): "YouTube: unexpected response (\(what))"
        case .stateMismatch: "YouTube sign-in returned an unexpected state. Try connecting again."
        case .timedOut: "YouTube sign-in timed out. Try connecting again."
        case .cancelled: "cancelled"
        case .io(let m): m
        }
    }
}
