import EditDayCore
import EditDayPipeline
import SwiftUI

/// The volume of a sound over its waveform: what plays (points, fades and ducking together) as a filled line, and on the selected
/// clip the volume points, to drag. Louder is higher. A drag is drafted here and saved once, on release.
struct VolumeLine: View {
    let model: ProjectModel
    let track: ProjectAudioTrack
    let span: WaveformSpan
    /// Length of the whole recording.
    let duration: Double
    let scale: Double
    /// Timeline second at the left edge of what is shown, and its size.
    let from: Double
    let size: CGSize
    let selected: Bool
    let save: (VolumeCurve, EditBase) -> Void
    @State private var draft: (index: Int, start: VolumeCurve, curve: VolumeCurve, base: EditBase)?
    @Environment(\.isEnabled) private var enabled

    static let inset = 5.0
    private static let pointSize = 8.0, reach = 16.0

    private var stored: VolumeCurve { VolumeCurve(track.volumeKeyframes) }

    static func text(_ gainDB: Double) -> String {
        gainDB <= VolumeCurve.bottom ? "−∞ dB" : "\(gainDB.formatted(.number.precision(.fractionLength(0...1)))) dB".replacing("-", with: "−")
    }

    /// Square root of the amplitude: −12 dB is halfway down.
    static func y(_ amplitude: Double, height: Double) -> Double { inset + (1 - max(0, amplitude).squareRoot()) * (height - 2 * inset) }
    static func gainDB(y: Double, height: Double) -> Double {
        let part = min(1, max(0, 1 - (y - inset) / max(1, height - 2 * inset)))
        return (VolumeCurve.decibels(part * part) * 2).rounded() / 2
    }

    var body: some View {
        let curve = draft?.curve ?? stored
        var changed = track
        let _ = changed.volumeKeyframes = curve.stored
        let shape = TrackEnvelope(changed, duration: duration, timeline: model.content.timeline)
        ZStack(alignment: .topLeading) {
            if shape.duck != nil || !curve.keys.isEmpty {
                let heard = path { shape.gain(at: span.recording(at: $0), output: $0) }
                // What is taken away is shaded, so that the ducking shows on any waveform.
                Path { path in
                    path.addPath(heard)
                    path.addLine(to: CGPoint(x: size.width, y: 0))
                    path.addLine(to: .zero)
                    path.closeSubpath()
                }
                .fill(Surface.panel.opacity(0.55)).allowsHitTesting(false)
                heard.stroke(Color.primary.opacity(0.7), lineWidth: 1).allowsHitTesting(false)
            }
            if selected {
                path { curve.amplitude(at: span.recording(at: $0)) }.stroke(Surface.accent, lineWidth: 1.5).allowsHitTesting(false)
                ForEach(Array(curve.keys.enumerated()), id: \.offset) { index, key in
                    if let x = x(of: key.time) { point(index, key, x: x) }
                }
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .onChange(of: track.volumeKeyframes) { draft = nil }
        // A save that failed goes back to what is stored.
        .onChange(of: model.timeline.committing) { _, busy in if !busy { draft = nil } }
    }

    /// Adds a point where the clip was double-clicked, at the volume it has there.
    static func adding(at x: Double, to track: ProjectAudioTrack, span: WaveformSpan, from: Double, scale: Double) -> VolumeCurve {
        let curve = VolumeCurve(track.volumeKeyframes), at = span.recording(at: from + x / scale)
        return curve.setting(curve.gainDB(at: at), at: at)
    }

    private func x(of recording: Double) -> Double? {
        let time = span.time(ofRecording: recording)
        guard time >= span.range.lowerBound - 1e-6, time <= span.range.upperBound + 1e-6 else { return nil }
        let x = (time - from) * scale
        return x >= -1 && x <= size.width + 1 ? x : nil
    }

    private func path(_ amplitude: (Double) -> Double) -> Path {
        Path { path in
            var x = 0.0
            while true {
                let point = CGPoint(x: x, y: Self.y(amplitude(from + x / scale), height: size.height))
                if x == 0 { path.move(to: point) } else { path.addLine(to: point) }
                guard x < size.width else { break }
                x = min(size.width, x + 2)
            }
        }
    }

    private func point(_ index: Int, _ key: VolumeKeyframe, x: Double) -> some View {
        let y = Self.y(VolumeCurve.amplitude(key.gainDB), height: size.height)
        return Circle().fill(Surface.accent).overlay(Circle().strokeBorder(.white, lineWidth: 1.5))
            .frame(width: Self.pointSize, height: Self.pointSize)
            .frame(width: Self.reach, height: Self.reach).contentShape(Rectangle())
            .overlay(alignment: x > size.width - 64 ? .leading : .trailing) {
                if draft?.index == index {
                    Text(Self.text(key.gainDB)).font(.caption2.monospacedDigit()).fixedSize().padding(.horizontal, 4)
                        .background(Surface.raised, in: RoundedRectangle(cornerRadius: 4))
                        .offset(x: x > size.width - 64 ? -52 : 52).allowsHitTesting(false)
                }
            }
            .highPriorityGesture(drag(index))
            .contextMenu { Button("Remove Volume Point") { remove(key) } }
            .help("Volume \(Self.text(key.gainDB)). Drag to change, right-click to remove.")
            .accessibilityElement().accessibilityLabel("Volume point").accessibilityValue(Self.text(key.gainDB))
            .accessibilityAdjustableAction { direction in
                let gain = key.gainDB + (direction == .increment ? 1 : -1)
                save(stored.moving(index, to: key.time, gainDB: gain, limits: key.time...key.time), model.base)
            }
            .accessibilityAction(named: "Remove") { remove(key) }
            .offset(x: x - Self.reach / 2, y: y - Self.reach / 2)
    }

    private func drag(_ index: Int) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { value in
                guard !model.timeline.committing else { return }
                if draft == nil { draft = (index, stored, stored, model.base); model.playback.pause() }
                guard var now = draft, now.start.keys.indices.contains(now.index) else { return }
                let key = now.start.keys[now.index]
                // A few points of slack, so that changing the volume does not move it in time.
                let aside = value.translation.width, moved = abs(aside) < 4 ? 0 : aside - (aside > 0 ? 4 : -4)
                let first = span.recording(at: span.range.lowerBound), last = span.recording(at: span.range.upperBound)
                let y = Self.y(VolumeCurve.amplitude(key.gainDB), height: size.height) + value.translation.height
                let gain = abs(value.translation.height) < 1 ? key.gainDB : Self.gainDB(y: y, height: size.height)
                now.curve = now.start.moving(now.index, to: span.recording(at: span.time(ofRecording: key.time) + moved / scale), gainDB: gain, limits: first...last)
                draft = now
            }
            .onEnded { _ in
                guard let now = draft else { return }
                if now.curve == now.start { draft = nil } else { save(now.curve, now.base) }
            }
    }

    private func remove(_ key: VolumeKeyframe) {
        guard let less = stored.removing(near: key.time, reach: 1e-6) else { return }
        save(less, model.base)
    }
}
