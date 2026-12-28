import EditDayCore
import EditDayPipeline
import EditDayServices
import Foundation
import SwiftUI

/// Scratch-copy helpers for `--snapshot` kinds that must not touch the real project.
extension SnapshotKind {
    /// Two short synthetic tracks in the scratch copy's `assets/audio`.
    static func addSampleAudio(to dir: URL) throws {
        let fm = FileManager.default
        let audio = dir.appendingPathComponent("assets/audio")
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
        mix.tracks[0].duck = AudioDuck()
        mix.tracks[0].volumeKeyframes = [(0.5, -30.0), (3, 0), (9, 0), (12, -9)].map { VolumeKeyframe(time: $0.0, gainDB: $0.1) }
        let value = mix, base = model.base
        guard await model.commit({ s throws(PipelineError) in try await s.setAudioMix(value, expected: base) }) else {
            throw PipelineError.user(model.errorMessage ?? "sample audio failed")
        }
    }

    /// A throwaway project dir: `project.json`, `derived/` and `assets/` copied, media and other folders linked, no history.
    static func scratchCopy(of source: URL) throws -> URL {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("editday-snapshot-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for name in try fm.contentsOfDirectory(atPath: source.path) where name != ".history" && name != ".lock" {
            let from = source.appendingPathComponent(name), to = dir.appendingPathComponent(name)
            // Linked assets would count as outside the project, and renders would land in the original.
            if ["project.json", "derived", "assets"].contains(name) {
                try fm.copyItem(at: from, to: to)
            } else {
                try fm.createSymbolicLink(at: to, withDestinationURL: from)
            }
        }
        return dir
    }

    /// Made-up results, so that no snapshot asks a service. One has no preview, as when a service refuses it.
    @MainActor
    static func imagePanel(_ model: ProjectModel, offline: Bool, width: Double) -> some View {
        let samples = [("Induction coil on a workbench", "BY-SA 4.0", 0.55), ("Coil", "CC0 1.0", 0.1), ("A copper coil with a very long and winding title", "unknown", 0.75), ("", "BY 2.0", 0)]
        let results = samples.enumerated().map { i, sample in
            AssetCandidate(id: "\(i)", service: i == 2 ? "brave" : "openverse", title: sample.0, url: "", pageURL: "https://example.com",
                           width: i == 3 ? nil : 4032 / (i + 1), height: 3024 / (i + 1), license: sample.1,
                           attribution: "\"\(sample.0)\" by Ann Example is licensed under CC", mediaType: .photo)
        }
        var pictures: [String: CGImage] = [:]
        for (i, sample) in samples.enumerated() where sample.2 > 0 {
            pictures["\(i)"] = ImageRenderer(content: Color(hue: sample.2, saturation: 0.4, brightness: 0.6).frame(width: 160, height: 90 + CGFloat(i) * 60)).cgImage
        }
        model.images = offline ? ImageSearch(projectDir: model.directory, still: .failed("You are offline. Connect to the internet and try again."))
            : ImageSearch(projectDir: model.directory, still: .found, results: results, thumbnails: pictures)
        model.images.query = "induction coil"
        if !offline { model.images.selected = "0"; model.selection = 1...3 }
        model.mediaTab = .images
        return WorkPanel(panel: .sources, model: model, scrollable: false).frame(width: width, height: 560).background(Surface.panel)
    }
}
