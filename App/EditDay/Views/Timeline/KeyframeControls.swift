import EditDayCore
import SwiftUI

/// Shared controls for a property track. Times are in output seconds.
struct KeyframeControls: View {
    let times: [Double]
    let now: Double
    let grid: FrameGrid
    let canInsert: Bool
    let interpolation: KeyframeInterpolation?
    let insertOrRemove: () -> Void
    let seek: (Double) -> Void
    let setInterpolation: (KeyframeInterpolation) -> Void
    let clear: () -> Void
    var hasKeys: Bool? = nil
    var inline = false
    var noun = "keyframe"

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: inline ? 5 : 8) {
                Button { navigate(forward: false) } label: { Image(systemName: "backward.end") }
                    .help("Previous \(noun)").accessibilityLabel("Previous \(noun)")
                Button(action: insertOrRemove) {
                    Image(systemName: interpolation == nil ? "diamond" : "diamond.fill")
                }
                .help(interpolation == nil ? "Add \(noun) at the playhead" : "Remove \(noun)")
                .accessibilityLabel(interpolation == nil ? "Add \(noun)" : "Remove \(noun)")
                .disabled(!canInsert)
                Button { navigate(forward: true) } label: { Image(systemName: "forward.end") }
                    .help("Next \(noun)").accessibilityLabel("Next \(noun)")
                if !inline { Spacer() }
                Button("Clear", action: clear).disabled(!(hasKeys ?? !times.isEmpty))
                if inline, let interpolation {
                    Menu {
                        interpolationPicker(interpolation)
                    } label: {
                        Image(systemName: "waveform.path")
                    }
                    .help("Interpolation")
                }
            }
            .buttonStyle(.borderless)
            if !inline, let interpolation {
                interpolationPicker(interpolation).font(.caption)
            }
        }
    }

    private func interpolationPicker(_ interpolation: KeyframeInterpolation) -> some View {
        Picker("Interpolation", selection: Binding(get: { interpolation }, set: { setInterpolation($0) })) {
            Text("Smooth").tag(KeyframeInterpolation.smooth)
            Text("Linear").tag(KeyframeInterpolation.linear)
            Text("Hold").tag(KeyframeInterpolation.hold)
        }
    }

    private func navigate(forward: Bool) {
        let halfFrame = grid.seconds(1) / 2
        let time = forward ? times.first { $0 > now + halfFrame } : times.last { $0 < now - halfFrame }
        if let time { seek(time) }
    }
}

struct KeyframeTimelineMarkers: View {
    let times: [Double]
    let start: Double
    let pixelsPerSecond: Double
    let now: Double
    let grid: FrameGrid
    /// Dimmed when the clip is not selected.
    var dimmed = false
    let seek: (Double) -> Void
    /// Output time of the selected key, if it is on this clip.
    var selectedTime: Double?
    var select: ((Double) -> Void)?
    /// Called with a key's output time and where it was dropped.
    var move: ((Double, Double) -> Void)?
    var style = KeyframeMarkerStyle.key

    var body: some View {
        ForEach(times, id: \.self) { time in
            KeyframeMarker(time: time, start: start, pixelsPerSecond: pixelsPerSecond, dimmed: dimmed,
                           current: abs(now - time) <= grid.seconds(1) / 2,
                           selected: selectedTime.map { abs($0 - time) < 1e-6 } ?? false,
                           seek: { select?(time); seek($0) }, move: move, style: style)
        }
    }
}

/// How a curve's diamonds look, so two curves on one clip can be told apart.
struct KeyframeMarkerStyle {
    let symbol: String
    let y: CGFloat
    let name: String
    /// For the UI tests.
    let identifier: String

    static let key = Self(symbol: "diamond.fill", y: 8, name: "Keyframe", identifier: "keyframe-marker")
    /// Camera stops sit on their own row under the transform keys.
    static let cameraStop = Self(symbol: "diamond.inset.filled", y: 23, name: "Camera stop", identifier: "camera-stop-marker")
}

/// One diamond: click seeks, drag moves the key along the clip.
private struct KeyframeMarker: View {
    let time: Double
    let start: Double
    let pixelsPerSecond: Double
    let dimmed: Bool
    let current: Bool
    let selected: Bool
    let seek: (Double) -> Void
    let move: ((Double, Double) -> Void)?
    let style: KeyframeMarkerStyle
    @State private var dragX: CGFloat?

    var body: some View {
        Image(systemName: style.symbol)
            .font(.system(size: 9))
            .foregroundStyle(current ? Color.yellow : Color.white)
            .overlay { if selected { Image(systemName: "diamond").font(.system(size: 14)).foregroundStyle(Color.accentColor) } }
            .opacity(dimmed && dragX == nil ? 0.55 : 1)
            .shadow(color: .black, radius: 2)
            .frame(width: 14, height: 14)
            .contentShape(Rectangle())
            .highPriorityGesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged { if move != nil, abs($0.translation.width) >= 3 { dragX = $0.translation.width } }
                .onEnded { value in
                    dragX = nil
                    if abs(value.translation.width) < 3 { seek(time) }
                    else { move?(time, time + value.translation.width / pixelsPerSecond) }
                })
            .position(x: max(7, (time - start) * pixelsPerSecond) + (dragX ?? 0), y: style.y)
            .help("\(style.name): click to select it (⌫ removes it), drag to move it")
            .accessibilityLabel(style.name).accessibilityIdentifier(style.identifier)
    }
}
