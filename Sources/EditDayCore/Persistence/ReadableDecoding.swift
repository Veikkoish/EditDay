import Foundation

/// What is wrong with a JSON file, for someone who edited it by hand.
public enum ReadableDecoding {
    public static func message(_ error: any Error) -> String {
        guard let error = error as? DecodingError else { return error.localizedDescription }
        switch error {
        case .dataCorrupted(let context):
            let detail = (context.underlyingError as NSError?)?.userInfo[NSDebugDescriptionErrorKey] as? String
            guard context.codingPath.isEmpty else { return "“\(path(context.codingPath))”: \(context.debugDescription)" }
            return "it is not valid JSON" + (detail.map { " (\(lowercasedFirst($0)))" } ?? "")
        case .keyNotFound(let key, let context):
            return context.codingPath.isEmpty ? "“\(key.stringValue)” is missing" : "“\(key.stringValue)” is missing in “\(path(context.codingPath))”"
        case .typeMismatch(_, let context), .valueNotFound(_, let context):
            return context.codingPath.isEmpty ? "it should be a JSON object" : "“\(path(context.codingPath))” has the wrong kind of value"
        @unknown default:
            return error.localizedDescription
        }
    }

    /// `cuts[2].in`
    static func path(_ keys: [any CodingKey]) -> String {
        keys.reduce("") { text, key in
            if let index = key.intValue { return text + "[\(index)]" }
            return text.isEmpty ? key.stringValue : text + "." + key.stringValue
        }
    }

    private static func lowercasedFirst(_ text: String) -> String {
        let text = text.hasSuffix(".") ? String(text.dropLast()) : text
        return text.prefix(1).lowercased() + text.dropFirst()
    }
}
