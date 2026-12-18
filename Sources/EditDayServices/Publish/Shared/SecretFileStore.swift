import Foundation

/// One Codable value in an owner-only file: written 0600 via temp + rename, in a 0700 directory.
public struct SecretFileStore<Value: Codable & Sendable>: Sendable {
    public let file: URL

    public init(file: URL) { self.file = file }

    /// Nil when there is no file or it can't be read.
    public func load() -> Value? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(Value.self, from: data)
    }

    public func save(_ value: Value) throws(SocialError) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(value) else { throw .io("cannot encode \(file.lastPathComponent)") }
        do { try PrivateFile.write(data, to: file) } catch { throw .io(error.message) }
    }

    public func delete() throws(SocialError) {
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        do { try FileManager.default.removeItem(at: file) } catch { throw .io("cannot delete \(file.path)") }
    }
}
