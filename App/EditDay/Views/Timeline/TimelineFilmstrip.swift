import EditDayCore
import EditDayPipeline
import SwiftUI

struct TimelineFilmstrip: View {
    let url: URL
    let from: Double
    let to: Double
    let cacheDirectory: URL
    @State private var frames: [CGImage] = []
    @Environment(\.filmstripFrames) private var snapshot
    private var key: String { Self.key(url, from: from, to: to) }
    private var shown: [CGImage] { snapshot[key] ?? frames }

    var body: some View {
        GeometryReader { geo in
            if !shown.isEmpty {
                HStack(spacing: 0) {
                    ForEach(shown.indices, id: \.self) { i in
                        Image(decorative: shown[i], scale: 1).resizable().scaledToFill()
                            .frame(width: geo.size.width / CGFloat(shown.count), height: geo.size.height).clipped()
                    }
                }
            }
        }
        .opacity(0.4).allowsHitTesting(false).accessibilityHidden(true)
        .task(id: key) {
            frames = []
            guard snapshot[key] == nil else { return }
            let loaded = await MediaPoster.filmstrip(url, from: from, to: to, cacheDirectory: cacheDirectory)
            guard !Task.isCancelled else { return }
            frames = loaded
        }
    }
    static func key(_ url: URL, from: Double, to: Double) -> String { "\(url.path):\(from):\(to)" }

    static func preload(projectDir: URL, cacheDirectory: URL) async throws(PipelineError) -> [String: [CGImage]] {
        let inputs = try RenderInputs.load(projectDir: projectDir)
        var result: [String: [CGImage]] = [:]
        for entry in inputs.detailed.map.entries.prefix(16) {
            guard let url = inputs.sources[entry.sourceId] else { continue }
            let shown = entry.shownRange, key = key(url, from: shown.lowerBound, to: shown.upperBound)
            result[key] = await MediaPoster.filmstrip(url, from: shown.lowerBound, to: shown.upperBound, cacheDirectory: cacheDirectory)
        }
        return result
    }
}

extension EnvironmentValues {
    @Entry var filmstripFrames: [String: [CGImage]] = [:]
}
