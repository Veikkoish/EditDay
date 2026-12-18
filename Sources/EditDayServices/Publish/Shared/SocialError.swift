import Foundation

/// Errors of the Instagram and TikTok clients. No case ever carries a token, code, verifier or capability URL.
public enum SocialError: Error, Equatable, Sendable {
    case setup(String)
    case reconnect
    case invalid(String)
    case inFlight
    /// A non-success answer. `code` is a short sanitized identifier (HTTP status, numeric or snake_case error code).
    case remote(code: String)
    /// A `URLError` code; 0 when unknown.
    case network(code: Int)
    case io(String)
    case cancelled
    /// The request may or may not have taken effect.
    case unknownOutcome

    public var message: String {
        switch self {
        case .setup(let m), .invalid(let m), .io(let m): m
        case .reconnect: "the sign-in no longer works; connect again"
        case .inFlight: "another sign-in or upload is in progress; try again in a moment"
        case .remote(let code): "request failed (\(code))"
        case .network(let code): "network error \(code)"
        case .cancelled: "cancelled"
        case .unknownOutcome: "the request may or may not have taken effect"
        }
    }

    /// Keeps only characters of a short error identifier, so server text can't smuggle secrets or URLs into messages.
    public static func sanitizedCode(_ raw: String) -> String {
        guard !raw.contains("://"), !raw.contains("/") else { return "" }
        let kept = raw.unicodeScalars.filter {
            $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "_-. ".unicodeScalars.contains($0))
        }
        return String(String(String.UnicodeScalarView(kept)).prefix(64))
    }
}
