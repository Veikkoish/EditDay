import EditDayCore
import EditDayPipeline
import SwiftUI

/// The waveform of one stretch of sound, from timeline time `from` at its left end.
struct SoundShape: View {
    let span: WaveformSpan
    let peaks: [UInt8]
    let scale: Double
    let from: Double
    var opacity = 0.7

    var body: some View {
        Canvas { context, size in
            guard !peaks.isEmpty, scale > 0 else { return }
            let mid = size.height / 2
            var path = Path()
            for x in stride(from: 0, to: size.width, by: 2) {
                let t = from + x / scale
                guard let peak = span.peak(peaks, from: t, to: t + 2 / scale) else { continue }
                let h = max(0.5, sqrt(Double(peak) / 255) * mid)
                path.move(to: CGPoint(x: x, y: mid - h))
                path.addLine(to: CGPoint(x: x, y: mid + h))
            }
            context.stroke(path, with: .color(Color.primary.opacity(opacity)), lineWidth: 1.2)
        }
        .allowsHitTesting(false)
    }
}

/// The row of a voice-over that is being recorded. It becomes an ordinary audio row when the take is saved.
struct VoiceTakeLane: View {
    let voice: VoiceRecording
    let viewport: TimelineViewport

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Color.red.opacity(0.06)
                ForEach(Array(voice.waveform.enumerated()), id: \.offset) { _, piece in
                    let left = max(0, viewport.x(at: piece.span.range.lowerBound))
                    let right = min(geo.size.width, viewport.x(at: piece.span.range.upperBound))
                    if right > left {
                        SoundShape(span: piece.span, peaks: piece.peaks, scale: viewport.pixelsPerSecond, from: viewport.time(at: left))
                            .frame(width: right - left)
                            .background(Color.red.opacity(0.35), in: RoundedRectangle(cornerRadius: 3))
                            .offset(x: left)
                    }
                }
            }
        }
        .clipped()
        .accessibilityElement()
        .accessibilityLabel("Voice-over being recorded")
        .accessibilityIdentifier("voice-take")
    }
}
