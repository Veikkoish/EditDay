import Foundation

/// A place the camera rests on. `time` is when it arrives, in overlay-local seconds.
public struct CameraStop: Codable, Sendable, Equatable {
    public var time: Double
    public var hold: Double
    public var view: CameraView

    public init(time: Double, hold: Double = 0, view: CameraView) {
        self.time = time; self.hold = hold; self.view = view
    }

    enum CodingKeys: String, CodingKey { case time, hold, view }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        time = try c.decode(Double.self, forKey: .time)
        hold = try c.decodeIfPresent(Double.self, forKey: .hold) ?? 0
        view = try c.decode(CameraView.self, forKey: .view)
    }
}

/// Ready-made camera moves, shared by the app, the CLI and agents.
public enum CameraPreset: String, Codable, Sendable, CaseIterable {
    case pushIn, pullOut, panLeft, panRight, panUp, panDown, tabletop

    public var title: String {
        switch self {
        case .pushIn: "Push In"
        case .pullOut: "Pull Out"
        case .panLeft: "Pan Left"
        case .panRight: "Pan Right"
        case .panUp: "Pan Up"
        case .panDown: "Pan Down"
        case .tabletop: "Tabletop"
        }
    }

    /// Keys over `range` (local seconds), around `focus`. Pans say where the camera goes, not the picture.
    public func keys(over range: ClosedRange<Double>, focus: CameraView = .init()) -> [CameraKeyframe] {
        let a = range.lowerBound, length = range.upperBound - range.lowerBound
        guard a.isFinite, a >= 0, length.isFinite, length > 0 else { return [] }
        func move(_ from: CameraView, _ to: CameraView) -> [CameraKeyframe] {
            [CameraKeyframe(time: a, view: from), CameraKeyframe(time: range.upperBound, view: to)]
        }
        func view(_ dx: Double, _ dy: Double, _ zoom: Double, _ turn: Double = 0) -> CameraView {
            let z = min(CameraView.zoomRange.upperBound, focus.zoom * zoom)
            return CameraView(x: min(1, max(0, focus.x + dx / z)), y: min(1, max(0, focus.y + dy / z)),
                              zoom: z, rotation: focus.rotation + turn)
        }
        switch self {
        case .pushIn: return move(focus, view(0, 0, 1.35))
        case .pullOut: return move(view(0, 0, 1.35), focus)
        case .panLeft: return move(view(0.2, 0, 1.4), view(-0.2, 0, 1.4))
        case .panRight: return move(view(-0.2, 0, 1.4), view(0.2, 0, 1.4))
        case .panUp: return move(view(0, 0.2, 1.4), view(0, -0.2, 1.4))
        case .panDown: return move(view(0, -0.2, 1.4), view(0, 0.2, 1.4))
        case .tabletop:
            // A sheet slid by hand under a fixed camera: rest, slide, rest, slide, rest, each time a little turned.
            let views = [view(-0.3, -0.25, 1.9, -1.5), view(0.3, 0, 1.9, 1.2), view(-0.1, 0.3, 1.9, -0.8)]
            let rest = length * 0.2, slide = length * 0.2
            return CameraPath.keys(stops: views.enumerated().map { i, v in
                CameraStop(time: a + Double(i) * (rest + slide), hold: rest, view: v)
            })
        }
    }
}

public enum CameraPath {
    /// Keys for a list of stops: the camera rests for each `hold` and glides in between.
    /// A hold that would run past the next arrival is shortened to leave room for the move.
    public static func keys(stops: [CameraStop]) -> [CameraKeyframe] {
        let stops = stops.filter { $0.time.isFinite && $0.time >= 0 && $0.hold.isFinite && $0.view.isValid }
            .sorted { $0.time < $1.time }
        var keys: [CameraKeyframe] = []
        for (i, stop) in stops.enumerated() {
            keys.append(CameraKeyframe(time: stop.time, view: stop.view))
            let next = i + 1 < stops.count ? stops[i + 1].time : .infinity
            let leave = min(stop.time + stop.hold, stop.time + (next - stop.time) * 0.8)
            if stop.hold > 0, leave > stop.time { keys.append(CameraKeyframe(time: leave, view: stop.view)) }
        }
        return KeyframeCurve.ordered(keys)
    }

    /// The closest zoom of a path, for decoding stills sharp enough.
    public static func maxZoom(_ keys: [CameraKeyframe]) -> Double {
        keys.filter(\.isValid).map(\.view.zoom).max() ?? 1
    }
}
