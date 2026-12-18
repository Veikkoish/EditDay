import Foundation

extension ProjectAudio {
    public static let publishingPlatforms = ["youtube", "instagram", "tiktok"]

    public func forPlatform(_ platform: String?) -> ProjectAudio {
        let destinations = platform.map { [$0] } ?? Self.publishingPlatforms
        var mix = self
        mix.tracks = tracks.filter { track in
            destinations.allSatisfy { destination in
                (track.platforms?.contains(destination) ?? true) &&
                (track.licensedPlatforms?.contains(destination) ?? true)
            }
        }
        return mix
    }

    public var credits: [String] {
        var seen = Set<String>()
        return tracks.compactMap { track in
            guard !track.level.muted, let credit = track.attribution?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !credit.isEmpty, seen.insert(credit).inserted else { return nil }
            return credit
        }
    }
}
