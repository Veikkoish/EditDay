import CryptoKit
import Foundation

/// Request building and response reading for graph.facebook.com. Tokens go in `Authorization`, never in a query.
enum GraphAPI {
    static let version = "v27.0"
    static let base = "https://graph.facebook.com/\(version)"

    static func appsecretProof(token: String, secret: String) -> String {
        let mac = HMAC<SHA256>.authenticationCode(for: Data(token.utf8), using: SymmetricKey(data: Data(secret.utf8)))
        return mac.map { String(format: "%02x", $0) }.joined()
    }

    static func escape(_ s: String) -> String {
        var allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }

    static func encode(_ fields: [(String, String)]) -> String {
        fields.map { "\(escape($0.0))=\(escape($0.1))" }.joined(separator: "&")
    }

    static func request(_ method: String, path: String, fields: [(String, String)], token: String?,
                        appSecret: String?) throws(SocialError) -> URLRequest {
        var fields = fields
        if let token, let appSecret { fields.append(("appsecret_proof", appsecretProof(token: token, secret: appSecret))) }
        let inBody = method == "POST"
        var string = "\(base)/\(path)"
        if !inBody, !fields.isEmpty { string += "?" + encode(fields) }
        guard let url = URL(string: string) else { throw .invalid("cannot build the Instagram request") }
        var request = URLRequest(url: url)
        request.httpMethod = method
        if inBody {
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(encode(fields).utf8)
        }
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        return request
    }

    struct Failure {
        var code: Int?
        var subcode: Int?
        var transient: Bool
    }

    static func failure(in response: SocialResponse) -> Failure? {
        guard let error = response.json?["error"] as? [String: Any] else { return nil }
        return Failure(code: (error["code"] as? NSNumber)?.intValue,
                       subcode: (error["error_subcode"] as? NSNumber)?.intValue,
                       transient: (error["is_transient"] as? Bool) ?? false)
    }

    /// The error for a non-success answer: numeric codes only, never Meta's message text.
    static func error(for response: SocialResponse) -> SocialError {
        let failure = failure(in: response)
        if response.status == 401 || failure?.code == 190 { return .reconnect }
        var code = "HTTP \(response.status)"
        if let value = failure?.code { code += ", code \(value)" }
        if let value = failure?.subcode { code += ", subcode \(value)" }
        return .remote(code: code)
    }

    static func object(_ response: SocialResponse) throws(SocialError) -> [String: Any] {
        guard (200..<300).contains(response.status) else { throw error(for: response) }
        guard let json = response.json, json["error"] == nil else { throw error(for: response) }
        return json
    }
}
