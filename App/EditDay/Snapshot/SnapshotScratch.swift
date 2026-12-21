import EditDayCore
import EditDayPipeline
import Foundation

/// Scratch-copy helpers for `--snapshot` kinds that must not touch the real project.
extension SnapshotKind {
    /// A real `assets` folder in a scratch copy (its children stay symlinks), so renders land in the copy only.
    static func detachAssets(of dir: URL) throws {
        let fm = FileManager.default
        let assets = dir.appendingPathComponent("assets")
        let original = try? fm.destinationOfSymbolicLink(atPath: assets.path)
        if original != nil { try fm.removeItem(at: assets) }
        try fm.createDirectory(at: assets, withIntermediateDirectories: true)
        for name in (original.flatMap { try? fm.contentsOfDirectory(atPath: $0) }) ?? [] {
            try fm.createSymbolicLink(at: assets.appendingPathComponent(name),
                                      withDestinationURL: URL(fileURLWithPath: original!).appendingPathComponent(name))
        }
    }

    /// Two short synthetic tracks under a real `assets/audio` of the scratch copy (the original stays untouched).
    static func addSampleAudio(to dir: URL) throws {
        let fm = FileManager.default
        let assets = dir.appendingPathComponent("assets")
        let original = try? fm.destinationOfSymbolicLink(atPath: assets.path)
        if original != nil {
            try fm.removeItem(at: assets)
            try fm.createDirectory(at: assets, withIntermediateDirectories: true)
            for name in (try? fm.contentsOfDirectory(atPath: original!)) ?? [] where name != "audio" {
                try fm.createSymbolicLink(at: assets.appendingPathComponent(name),
                                          withDestinationURL: URL(fileURLWithPath: original!).appendingPathComponent(name))
            }
        }
        let audio = assets.appendingPathComponent("audio")
        try fm.createDirectory(at: audio, withIntermediateDirectories: true)
        for (name, hz, seconds) in [("bed.wav", 220.0, 20.0), ("voice.wav", 440.0, 12.0)] {
            let rate = 16_000
            var pcm = Data()
            for i in 0..<Int(seconds * Double(rate)) {
                let t = Double(i) / Double(rate)
                let envelope = 0.15 + 0.85 * abs(sin(t * 2.3)) * abs(sin(t * 0.7 + 1))
                var sample = Int16(20_000 * envelope * sin(2 * .pi * hz * t)).littleEndian
                withUnsafeBytes(of: &sample) { pcm.append(contentsOf: $0) }
            }
            var data = Data()
            func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
            func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
            data.append(contentsOf: Array("RIFF".utf8)); u32(UInt32(36 + pcm.count)); data.append(contentsOf: Array("WAVE".utf8))
            data.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1); u32(UInt32(rate)); u32(UInt32(rate * 2)); u16(2); u16(16)
            data.append(contentsOf: Array("data".utf8)); u32(UInt32(pcm.count)); data.append(pcm)
            try data.write(to: audio.appendingPathComponent(name))
        }
    }

    @MainActor
    static func commitSampleMix(_ model: ProjectModel) async throws {
        var mix = ProjectAudio()
        mix.tracks = [
            ProjectAudioTrack(id: UUID(), name: "Calm Day (Ada).wav", asset: "assets/audio/bed.wav", referenceSource: nil, offset: 0),
            ProjectAudioTrack(id: UUID(), name: "Mic.wav", asset: "assets/audio/voice.wav", referenceSource: nil, offset: 1.5),
        ]
        mix.tracks[0].level.gainDB = -18
        mix.tracks[1].level.muted = true
        let value = mix, base = model.base
        guard await model.commit({ s throws(PipelineError) in try await s.setAudioMix(value, expected: base) }) else {
            throw PipelineError.user(model.errorMessage ?? "sample audio failed")
        }
    }

    /// A throwaway project dir: `project.json` and `derived/` copied, media and other folders linked, no history.
    static func scratchCopy(of source: URL) throws -> URL {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("editday-snapshot-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for name in try fm.contentsOfDirectory(atPath: source.path) where name != ".history" && name != ".lock" {
            let from = source.appendingPathComponent(name), to = dir.appendingPathComponent(name)
            if name == "project.json" || name == "derived" {
                try fm.copyItem(at: from, to: to)
            } else {
                try fm.createSymbolicLink(at: to, withDestinationURL: from)
            }
        }
        return dir
    }
}
