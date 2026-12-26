import Foundation

/// Where the server is. The token goes there, so the address must be private on the way: https, or this very computer.
public enum InboxAddress {
    public static func parse(_ text: String) throws(InboxError) -> URL {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let full = text.contains("://") ? text : "https://" + text
        guard var parts = URLComponents(string: full), let host = parts.host?.lowercased(), !host.isEmpty, parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil, parts.path.isEmpty || parts.path == "/" else { throw .badAddress }
        parts.scheme = parts.scheme?.lowercased()
        parts.host = host
        parts.path = ""
        guard let url = parts.url, isPrivate(url) else { throw .badAddress }
        return url
    }

    public static func isPrivate(_ url: URL) -> Bool {
        switch url.scheme?.lowercased() {
        case "https": url.host() != nil
        case "http": ["127.0.0.1", "localhost", "::1"].contains(url.host()?.lowercased() ?? "")
        default: false
        }
    }
}

public enum InboxError: Error, Sendable, Equatable {
    case badAddress
    /// Not reachable: off, asleep, or this device is not in the private network.
    case unreachable
    case wrongCode
    /// Shut out on the server, or never let in.
    case notPaired
    case diskFull
    case unknownProject
    case refused(status: Int, word: String)
    case badAnswer
    case wrongBytes
    case file(String)
    case cancelled

    public var message: String {
        switch self {
        case .badAddress: "This is not a safe server address. It starts with https://."
        case .unreachable: "The server cannot be reached. Is it on, and is this device in the private network?"
        case .wrongCode: "The code is wrong or too old. Make a new one on the server."
        case .notPaired: "The server does not know this device any more. Connect it again."
        case .diskFull: "The server’s disk is full."
        case .unknownProject: "This project is not on the Mac’s list any more. Choose another one."
        case .refused(let status, let word): "The server refused this (\(status), \(word))."
        case .badAnswer: "The server gave an answer that makes no sense."
        case .wrongBytes: "The file did not arrive whole. Try again."
        case .file(let why): why
        case .cancelled: "Stopped."
        }
    }

    static func from(status: Int, body: Data) -> InboxError {
        let word = (try? JSONDecoder().decode([String: String].self, from: body))?["error"] ?? ""
        return switch word {
        case "wrong-code": .wrongCode
        case "unknown-device": .notPaired
        case "disk-full": .diskFull
        case "unknown-project": .unknownProject
        case "wrong-hash", "bad-part": .wrongBytes
        default: .refused(status: status, word: String(word.filter { $0.isASCII && ($0.isLetter || $0 == "-") }.prefix(30)))
        }
    }
}
