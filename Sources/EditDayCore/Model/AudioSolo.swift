import Foundation

/// What is heard alone while listening. Never part of the project.
public enum AudioSolo: Equatable, Sendable {
    case camera
    /// The clips of one audio row.
    case tracks(Set<UUID>)
}

extension ProjectAudio {
    /// The mix with everything but `solo` muted; a muted part that is soloed is heard. Unchanged when the soloed
    /// clips are gone.
    public func hearing(only solo: AudioSolo) -> ProjectAudio {
        var copy = self
        switch solo {
        case .camera:
            copy.camera.muted = false
            for i in copy.tracks.indices { copy.tracks[i].level.muted = true }
        case .tracks(let ids):
            guard tracks.contains(where: { ids.contains($0.id) }) else { return self }
            copy.camera.muted = true
            for i in copy.tracks.indices { copy.tracks[i].level.muted = !ids.contains(copy.tracks[i].id) }
        }
        return copy
    }

    /// The level a row of clips shows: that of its loudest clip.
    public func rowGainDB(_ ids: Set<UUID>) -> Double {
        tracks.filter { ids.contains($0.id) }.map(\.level.gainDB).max() ?? 0
    }

    /// Moves a row to `gainDB`, keeping the differences between its clips: it stops where the quietest is about to reach the
    /// bottom. A clip that is at the bottom already is silent on purpose and stays there while the others move.
    public func movingRow(_ ids: Set<UUID>, toGainDB gainDB: Double) -> ProjectAudio {
        guard gainDB.isFinite else { return self }
        let row = tracks.filter { ids.contains($0.id) }, loudest = rowGainDB(ids), bottom = -60.0
        let moving = loudest > bottom ? row.filter { $0.level.gainDB > bottom } : row
        var change = min(0, max(bottom, gainDB)) - loudest
        if let quietest = moving.map(\.level.gainDB).min(), row.contains(where: { $0.level.gainDB != loudest }) {
            change = max(change, min(0, bottom + 0.1 - quietest))
        }
        return moving.reduce(self) { $0.updatingTrack($1.id, gainDB: $1.level.gainDB + change) }
    }
}
