import EditDayCore
import EditDayServices
import Foundation

/// Resumable upload sessions, under the home's `secrets/` (a session URI is a capability).
struct SessionStore: Sendable {
    struct Entry: Codable, Sendable {
        var uri: YouTubeSessionURI
        var render: RenderFingerprint
        var title: String
        var description: String
        var privacy: YouTubePrivacy
        var started: Date
    }

    let paths: EditDayPaths

    func file(projectId: String) -> URL {
        let safe = String(projectId.map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") ? $0 : "_" })
        return paths.youtubeSessionsDir.appendingPathComponent("\(safe).json")
    }

    func load(projectId: String) -> Entry? {
        guard let data = try? Data(contentsOf: file(projectId: projectId)) else { return nil }
        return try? JSONDecoder().decode(Entry.self, from: data)
    }

    func save(_ entry: Entry, projectId: String) throws(PublishError) {
        do {
            guard let data = try? JSONEncoder().encode(entry) else { throw YouTubeError.io("encode") }
            try PrivateFile.write(data, to: file(projectId: projectId))
        } catch {
            throw .invalid("cannot save the upload session in \(paths.youtubeSessionsDir.path)")
        }
    }

    func delete(projectId: String) {
        try? FileManager.default.removeItem(at: file(projectId: projectId))
    }
}
