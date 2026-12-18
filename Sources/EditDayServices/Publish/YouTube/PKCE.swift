import CryptoKit
import Foundation
import Security

public struct PKCE: Sendable {
    public let verifier: String
    public let challenge: String
    public let state: String

    public static func make() throws(YouTubeError) -> PKCE {
        let verifier = try randomString(bytes: 48)  // 64 base64url characters
        return PKCE(verifier: verifier, challenge: challenge(for: verifier), state: try randomString(bytes: 24))
    }

    public static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    static func randomString(bytes count: Int) throws(YouTubeError) -> String {
        var bytes = [UInt8](repeating: 0, count: count)
        guard SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess else {
            throw .io("cannot generate random bytes")
        }
        return base64URL(Data(bytes))
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
