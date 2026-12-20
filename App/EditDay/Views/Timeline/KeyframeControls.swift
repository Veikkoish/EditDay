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

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: inline ? 5 : 8) {
                Button { navigate(forward: false) } label: { Image(systemName: "backward.end") }
                    .help("Previous keyframe")
                Button(action: insertOrRemove) {
                    Image(systemName: interpolation == nil ? "diamond" : "diamond.fill")
                }
                .help(interpolation == nil ? "Insert keyframe" : "Remove keyframe")
                .disabled(!canInsert)
                Button { navigate(forward: true) } label: { Image(systemName: "forward.end") }
                    .help("Next keyframe")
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
        Picker("Interpolation", selection: Binding(get: { interpolation }, set: setInterpolation)) {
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
    let seek: (Double) -> Void

    var body: some View {
        ForEach(times, id: \.self) { time in
            Image(systemName: "diamond.fill")
                .font(.system(size: 9))
                .foregroundStyle(abs(now - time) <= grid.seconds(1) / 2 ? Color.yellow : Color.white)
                .shadow(color: .black, radius: 2)
                .frame(width: 14, height: 14)
                .contentShape(Rectangle())
                .highPriorityGesture(TapGesture().onEnded { seek(time) })
                .position(x: max(7, (time - start) * pixelsPerSecond), y: 8)
                .help("Keyframe")
        }
    }
}
