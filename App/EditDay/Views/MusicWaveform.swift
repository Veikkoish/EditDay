import EditDayPipeline
import EditDayCore
import SwiftUI

/// A coarse waveform (about one bar per 3 pt) for a music row. Click or drag to play from that point.
/// Peaks are loaded lazily and cached by `LinkedWaveform`; the bars are reduced to a few dozen so drawing stays cheap.
struct MusicWaveform: View {
    let url: URL
    /// 0...1 while this track is previewing, nil otherwise.
    let progress: Double?
    let seek: (Double) -> Void
    @State private var bars: [Float] = []
    @State private var dragging: Double?

    private static let maxBars = 90

    var body: some View {
        GeometryReader { geo in
            let count = max(1, min(Self.maxBars, Int(geo.size.width / 3)))
            let shown = WaveformEnvelope.bars(bars, count: count)
            Canvas { context, size in
                let drawnCount = shown.isEmpty ? count : shown.count
                let step = size.width / CGFloat(drawnCount)
                let played = dragging ?? progress ?? -1
                for index in 0..<drawnCount {
                    let level = shown.isEmpty ? 0.12 : max(0.08, CGFloat(shown[index]))
                    let height = max(2, size.height * level)
                    let rect = CGRect(x: CGFloat(index) * step + step * 0.2, y: (size.height - height) / 2,
                                      width: step * 0.6, height: height)
                    let isPlayed = Double(index) / Double(drawnCount) < played
                    context.fill(Path(roundedRect: rect, cornerRadius: step * 0.3),
                                 with: .color(isPlayed ? Surface.accent : Color.primary.opacity(0.35)))
                }
                if let progress = dragging ?? progress {
                    let x = size.width * CGFloat(progress)
                    context.fill(Path(CGRect(x: x - 0.5, y: 0, width: 1, height: size.height)), with: .color(.primary))
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { dragging = min(1, max(0, $0.location.x / max(1, geo.size.width))) }
                .onEnded {
                    let fraction = min(1, max(0, $0.location.x / max(1, geo.size.width)))
                    dragging = nil
                    seek(fraction)
                })
        }
        .task(id: url) {
            let peaks = await LinkedWaveform.shared.peaks(file: url)
            guard !Task.isCancelled else { return }
            bars = WaveformEnvelope.bars(peaks.map { Float($0) / 255 }, count: Self.maxBars)
        }
        .help("Click to preview from that point")
        .accessibilityLabel("Waveform. Click to preview from that point")
    }

}
