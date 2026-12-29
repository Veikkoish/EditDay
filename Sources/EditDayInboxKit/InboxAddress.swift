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

/// What `pair` on the server shows, as a QR code for the phone and as a line to paste on the Mac: "EditDay phone https://… ABCDE-FGHJK".
/// Deliberately not a link: a page or message must not be able to connect a device to somebody else's server.
public struct InboxInvitation: Sendable, Equatable {
    public var role: String
    public var address: URL
    public var code: String

    public init?(_ text: String) {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard words.count == 4, words[0] == "EditDay", ["phone", "mac"].contains(words[1]), let address = try? InboxAddress.parse(words[2]),
              words[3].wholeMatch(of: /[A-Z2-9]{5}-[A-Z2-9]{5}/) != nil else { return nil }
        role = words[1]; self.address = address; code = words[3]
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

    /// Goes away by itself, so it is tried again.
    public var isPassing: Bool { self == .unreachable }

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
        // "parts-missing": what the server had of this file turned out bad, so it wants it again.
        case "wrong-hash", "bad-part", "parts-missing": .wrongBytes
        // Said by the HTTPS side in front of the server, or by a server that has too much to do.
        case "" where (502...504).contains(status): .unreachable
        // A stumble of the server's own; the next try may be fine.
        case "server": .unreachable
        default: .refused(status: status, word: String(word.filter { $0.isASCII && ($0.isLetter || $0 == "-") }.prefix(30)))
        }
    }
}
