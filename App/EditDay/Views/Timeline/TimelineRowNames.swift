import EditDayCore
import SwiftUI

/// The names at the left edge. A click on one hides the row (picture) or mutes it (sound); the row fades while it is off.
struct TimelineRowNames: View {
    static let width: CGFloat = 32
    let timeline: TimelineModel
    let trackHeight: Double
    /// A voice-over is being recorded, on a row of its own below the others.
    var recording = false

    var body: some View {
        VStack(spacing: 3) {
            Button { timeline.addVideoTrack() } label: { Image(systemName: "plus.square") }
                .buttonStyle(.plain).frame(height: 20).help("Add a video track")
            name(.captions, "CC", color: Lane.caption, what: "captions")
            ForEach(timeline.cutawayLanes, id: \.self) { lane in overlays(lane) }
            name(.picture, "V1", color: Lane.picture, what: "the main picture")
            name(.cameraSound, "A1", color: Lane.audio, what: "the camera's sound")
            ForEach(timeline.audioRows.indices, id: \.self) { row in
                name(.audio(row), "A\(row + 2)", color: .secondary, what: "A\(row + 2)")
                    .contextMenu { Button("Delete Track", role: .destructive) { timeline.deleteAudioRow(row) } }
            }
            if recording {
                Image(systemName: "mic.fill").foregroundStyle(.red).frame(maxWidth: .infinity).frame(height: trackHeight)
                    .help("The voice-over you are recording")
            }
            Spacer(minLength: 0)
        }
        .contextMenu {
            Button("Add Video Track") { timeline.addVideoTrack() }
            if !timeline.trackState.closedGraphics.isEmpty {
                Button("Show Graphics Tracks") { timeline.showGraphicsTracks() }
            }
        }
        .font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
        .frame(width: Self.width)
    }

    private func overlays(_ lane: Int) -> some View {
        let state = timeline.trackState, locked = state.locked.contains(lane), title = TimelineModel.laneName(lane)
        return name(.overlays(lane), title, color: locked ? .orange : lane < 0 ? Lane.video : .secondary,
                    what: lane == 1 ? "the front graphics" : lane == 0 ? "the back graphics" : "video track \(title)")
            .contextMenu {
                Button("Paste Overlays Here") { timeline.pasteOverlays(lane: lane) }.disabled(!timeline.canPasteOverlays || locked)
                Divider()
                Button(locked ? "Unlock Track" : "Lock Track") { timeline.toggleTrackLock(lane) }
                Button(state.hidden.contains(lane) ? "Show Track" : "Hide Track") { timeline.toggleTrackHidden(lane) }
                if lane < 0 {
                    Button(state.muted.contains(lane) ? "Unmute Track" : "Mute Track") { timeline.toggleTrackMuted(lane) }
                }
                Divider()
                Button("Delete Track", role: .destructive) { timeline.deleteTrack(lane) }.disabled(locked)
            }
    }

    private func name(_ row: TimelineModel.Row, _ title: String, color: Color, what: String) -> some View {
        let off = timeline.isOff(row), sound = row.isSound
        let symbol: String? = sound ? (off ? "speaker.slash.fill" : "speaker.wave.2") : off ? "eye.slash" : nil
        let action = sound ? (off ? "Unmute" : "Mute") : off ? "Show" : "Hide"
        return Button { timeline.toggle(row) } label: {
            HStack(spacing: 2) {
                Text(title)
                if let symbol { Image(systemName: symbol).font(.system(size: 8)) }
            }
            .foregroundStyle(off ? AnyShapeStyle(.tertiary) : AnyShapeStyle(color))
            .frame(maxWidth: .infinity).frame(height: trackHeight).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(action) \(what)")
        .accessibilityLabel("\(action) \(what)")
        .accessibilityIdentifier("row-\(title)")
    }
}

private extension TimelineModel.Row {
    var isSound: Bool {
        switch self {
        case .cameraSound, .audio: true
        case .captions, .overlays, .picture: false
        }
    }
}
