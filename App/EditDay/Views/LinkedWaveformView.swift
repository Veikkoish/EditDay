import EditDayCore
import EditDayPipeline
import SwiftUI

struct LinkedWaveformView: View {
    let timeline: RenderTimeline
    let projectDir: URL
    var viewport: TimelineViewport? = nil

    private struct Key: Hashable {
        let directory: URL
        let ids: Set<String>
    }
    private struct DataSet {
        let key: Key
        let peaks: [String: [UInt8]]
    }
    private var key: Key { Key(directory: projectDir, ids: Set(timeline.segments.map(\.sourceId))) }
    @State private var loaded: DataSet?
    private static var snapshot: DataSet?

    static func preload(timeline: RenderTimeline, projectDir: URL) async {
        let key = Key(directory: projectDir, ids: Set(timeline.segments.map(\.sourceId)))
        snapshot = DataSet(key: key, peaks: await LinkedWaveform.shared.peaks(projectDir: projectDir, ids: key.ids))
    }

    var body: some View {
        let request = key
        let data = loaded ?? Self.snapshot
        let sources = data?.key == request ? data?.peaks ?? [:] : [:]
        Canvas { context, size in
            guard size.width > 0, timeline.duration > 0 else { return }
            let scale = viewport?.pixelsPerSecond ?? size.width / timeline.duration
            let origin = viewport?.origin ?? 0
            let mid = size.height / 2
            // A clip without its camera sound keeps a faint waveform, so it can be switched on again.
            var path = Path(), faint = Path()
            for segment in timeline.segments {
                var heard = segment
                heard.includeAudio = nil
                let off = segment.includeAudio == false
                guard let peaks = sources[segment.sourceId], !peaks.isEmpty, let span = WaveformSpan(heard) else { continue }
                let left = max(0, (span.range.lowerBound - origin) * scale)
                let right = min(size.width, (span.range.upperBound - origin) * scale)
                guard left < right else { continue }
                for x in stride(from: left, to: right, by: 2) {
                    let t = origin + x / scale
                    guard let peak = span.peak(peaks, from: t, to: t + 2 / scale) else { continue }
                    let h = sqrt(Double(peak) / 255) * mid
                    if off {
                        faint.move(to: CGPoint(x: x, y: mid - h)); faint.addLine(to: CGPoint(x: x, y: mid + h))
                    } else {
                        path.move(to: CGPoint(x: x, y: mid - h)); path.addLine(to: CGPoint(x: x, y: mid + h))
                    }
                }
            }
            context.stroke(path, with: .color(Lane.audio), lineWidth: 1.3)
            context.stroke(faint, with: .color(Lane.audio.opacity(0.2)), lineWidth: 1.3)
        }
        .allowsHitTesting(false)
        .task(id: request) {
            let peaks = await LinkedWaveform.shared.peaks(projectDir: projectDir, ids: request.ids)
            if !Task.isCancelled { loaded = DataSet(key: request, peaks: peaks) }
        }
    }
}
