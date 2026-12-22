import AppKit
import EditDayCore
import SwiftUI

/// The round handle of the grading controls. The outline keeps it visible on light panels.
private struct Knob: View {
    var body: some View {
        Circle().fill(.white).overlay(Circle().strokeBorder(.black.opacity(0.3), lineWidth: 1)).frame(width: 12, height: 12)
    }
}

/// A grading slider: drag anywhere on the track (⌥ for fine steps), double-click to reset, click the number to type.
/// The knob moves with the hand and never jumps to the pointer, so small corrections stay small.
struct GradeSlider: View {
    let title: String
    let value: Double
    let range: ClosedRange<Double>
    /// Colours of the two ends, where the direction is a colour.
    var ends: (Color, Color)?
    /// Where the filled part starts.
    var origin = 0.0
    var reset = 0.0
    /// Exposure is typed and read in stops; everything else ×100, as graders count.
    var inStops = false
    let onChange: (Double) -> Void
    let onEnd: () -> Void
    @State private var last: CGFloat?
    @State private var typing = false
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(.callout).lineLimit(1).frame(width: 88, alignment: .leading)
                .onTapGesture(count: 2, perform: clear)
            GeometryReader { geo in track(geo.size.width) }.frame(height: 20)
            number.frame(width: 44, alignment: .trailing)
        }
        .frame(height: 24)
        .help("Drag to change, ⌥-drag for fine steps, double-click to reset. Click the number to type.")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(shown(value))
        .accessibilityAdjustableAction { direction in
            let step = (range.upperBound - range.lowerBound) / 40
            onChange(limit(value + (direction == .increment ? step : -step)))
            onEnd()
        }
    }

    private func track(_ width: CGFloat) -> some View {
        let span = range.upperBound - range.lowerBound
        let x = width * (value - range.lowerBound) / span, zero = width * (origin - range.lowerBound) / span
        return ZStack(alignment: .leading) {
            Capsule().fill(.quaternary).frame(height: 4)
            if let ends {
                Capsule().fill(LinearGradient(colors: [ends.0, ends.1], startPoint: .leading, endPoint: .trailing)).frame(height: 4).opacity(0.7)
            } else {
                Capsule().fill(Surface.accent).frame(width: abs(x - zero), height: 4).offset(x: min(x, zero))
            }
            Rectangle().fill(.tertiary).frame(width: 1, height: 8).offset(x: min(max(0, zero), width - 1))
            Knob().offset(x: x - 6)
        }
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 1)
            .onChanged { drag in
                let from = last ?? drag.startLocation.x
                last = drag.location.x
                let fine: CGFloat = NSEvent.modifierFlags.contains(.option) ? 0.2 : 1
                onChange(limit(value + (drag.location.x - from) / max(1, width) * span * fine))
            }
            .onEnded { _ in last = nil; onEnd() })
        .onTapGesture(count: 2, perform: clear)
    }

    @ViewBuilder private var number: some View {
        if typing {
            TextField("", text: $text).textFieldStyle(.plain).multilineTextAlignment(.trailing).font(.caption.monospacedDigit())
                .focused($focused)
                .onSubmit(finishTyping)
                .onExitCommand { typing = false }
                .onChange(of: focused) { if !focused { finishTyping() } }
                .onAppear { focused = true }
        } else {
            Text(shown(value)).font(.caption.monospacedDigit()).foregroundStyle(value == reset ? .secondary : .primary)
                .contentShape(Rectangle())
                .onTapGesture { text = shown(value); typing = true }
        }
    }

    private func finishTyping() {
        guard typing else { return }
        typing = false
        guard let number = Double(text.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)), number.isFinite else { return }
        let typed = limit(inStops ? number : number / 100)
        guard shown(typed) != shown(value) else { return }
        onChange(typed)
        onEnd()
    }

    private func clear() { onChange(reset); onEnd() }
    private func limit(_ v: Double) -> Double { min(max(v, range.lowerBound), range.upperBound) }
    private func shown(_ v: Double) -> String { inStops ? String(format: "%.2f", v == 0 ? 0 : v) : Self.format(v) }
    static func format(_ v: Double) -> String { String(Int((v * 100).rounded())) }
}

/// A colour wheel with its level under it. The puck follows the hand at half speed, so a push stays subtle.
struct GradeWheel: View {
    let title: String
    let wheel: ColorWheel
    /// Hue and amount.
    let onColor: (Double, Double) -> Void
    let onLevel: (Double) -> Void
    let onEnd: () -> Void
    @State private var last: CGPoint?

    /// The ring's colours, by angle clockwise from the right as SwiftUI counts them.
    private static let ring: [Color] = (0...24).map { step in
        let clockwise = Double(step) * 15, hue = (-clockwise - ScopePlot.angle(hue: 0)).truncatingRemainder(dividingBy: 360)
        return Color(hue: (hue < 0 ? hue + 360 : hue) / 360, saturation: 0.75, brightness: 0.9)
    }

    var body: some View {
        VStack(spacing: 4) {
            Text(title).font(.caption).foregroundStyle(wheel.isIdentity ? .secondary : .primary).accessibilityHidden(true)
            GeometryReader { geo in
                let size = min(geo.size.width, geo.size.height), radius = size / 2 - 6
                disc(radius: radius).frame(width: size, height: size).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(height: 96)
            LevelBar(title: title, value: wheel.level, onChange: onLevel, onEnd: onEnd)
            Text(GradeSlider.format(wheel.level)).font(.caption.monospacedDigit()).foregroundStyle(wheel.level == 0 ? .secondary : .primary)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity)
    }

    private var puck: CGPoint {
        let angle = ScopePlot.angle(hue: wheel.hue) * .pi / 180
        return CGPoint(x: cos(angle) * wheel.amount, y: -sin(angle) * wheel.amount)
    }

    private func disc(radius: CGFloat) -> some View {
        ZStack {
            Circle().fill(Surface.canvas)
            Circle().strokeBorder(AngularGradient(colors: Self.ring, center: .center), lineWidth: 4)
            Path { p in
                p.move(to: CGPoint(x: 0, y: radius + 6)); p.addLine(to: CGPoint(x: 2 * radius + 12, y: radius + 6))
                p.move(to: CGPoint(x: radius + 6, y: 0)); p.addLine(to: CGPoint(x: radius + 6, y: 2 * radius + 12))
            }.stroke(.primary.opacity(0.08))
            Circle().strokeBorder(.white, lineWidth: 2).background(Circle().fill(.black.opacity(0.25)))
                .overlay(Circle().strokeBorder(.black.opacity(0.3), lineWidth: 1).padding(-1))
                .frame(width: 12, height: 12).offset(x: puck.x * radius, y: puck.y * radius)
        }
        .contentShape(Circle())
        .gesture(DragGesture(minimumDistance: 1)
            .onChanged { drag in
                let from = last ?? drag.startLocation
                last = drag.location
                let speed: CGFloat = NSEvent.modifierFlags.contains(.option) ? 0.15 : 0.5
                let x = puck.x + (drag.location.x - from.x) / max(1, radius) * speed
                let y = puck.y + (drag.location.y - from.y) / max(1, radius) * speed
                var next = wheel
                next.amount = min(1, hypot(x, y))
                if next.amount > 1e-4 { next.hue = Double(atan2(-y, x)) * 180 / Double.pi - ScopePlot.angle(hue: 0) }
                next = next.clamped
                onColor(next.hue, next.amount)
            }
            .onEnded { _ in last = nil; onEnd() })
        .onTapGesture(count: 2) { onColor(0, 0); onEnd() }
        .help("Drag to push the color, ⌥-drag for fine steps, double-click to reset")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title) wheel")
        .accessibilityValue("hue \(Int(wheel.hue)), amount \(GradeSlider.format(wheel.amount))")
        .accessibilityAdjustableAction { direction in
            onColor(wheel.hue, min(1, max(0, wheel.amount + (direction == .increment ? 0.05 : -0.05))))
            onEnd()
        }
    }
}

private struct LevelBar: View {
    let title: String
    let value: Double
    let onChange: (Double) -> Void
    let onEnd: () -> Void
    @State private var last: CGFloat?

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary).frame(height: 4)
                Rectangle().fill(.tertiary).frame(width: 1, height: 8).offset(x: width / 2)
                Knob().offset(x: (value + 1) / 2 * width - 6)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1)
                .onChanged { drag in
                    let from = last ?? drag.startLocation.x
                    last = drag.location.x
                    let fine: CGFloat = NSEvent.modifierFlags.contains(.option) ? 0.2 : 0.7
                    onChange(min(1, max(-1, value + (drag.location.x - from) / max(1, width) * 2 * fine)))
                }
                .onEnded { _ in last = nil; onEnd() })
            .onTapGesture(count: 2) { onChange(0); onEnd() }
        }
        .frame(height: 16).padding(.horizontal, 8)
        .help("Brightness of this range. ⌥-drag for fine steps, double-click to reset")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title) level")
        .accessibilityValue(GradeSlider.format(value))
        .accessibilityAdjustableAction { direction in
            onChange(min(1, max(-1, value + (direction == .increment ? 0.05 : -0.05))))
            onEnd()
        }
    }
}

/// Curves: click to add a point, drag it, double-click to remove it.
struct GradeCurve: View {
    enum Channel: String, CaseIterable, Identifiable {
        case master = "All", red = "R", green = "G", blue = "B"
        var id: String { rawValue }
        var path: WritableKeyPath<ColorCurves, [CurvePoint]> & Sendable {
            switch self { case .master: \.master; case .red: \.red; case .green: \.green; case .blue: \.blue }
        }
        var name: String { switch self { case .master: "Master"; case .red: "Red"; case .green: "Green"; case .blue: "Blue" } }
        var color: Color { switch self { case .master: .primary; case .red: .red; case .green: .green; case .blue: .blue } }
    }

    let curves: ColorCurves
    let onChange: (WritableKeyPath<ColorCurves, [CurvePoint]> & Sendable, [CurvePoint]) -> Void
    let onEnd: () -> Void
    @State private var channel = Channel.master
    @State private var held: Int?

    private var points: [CurvePoint] {
        let own = curves[keyPath: channel.path]
        return own.isEmpty ? [CurvePoint(0, 0), CurvePoint(1, 1)] : own
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SegmentedBar(options: Channel.allCases, selection: $channel, label: { $0.rawValue }, help: { "\($0.name) curve" })
            GeometryReader { geo in canvas(geo.size) }.frame(height: 168)
        }
    }

    private func canvas(_ size: CGSize) -> some View {
        func place(_ p: CurvePoint) -> CGPoint { CGPoint(x: p.x * size.width, y: (1 - p.y) * size.height) }
        let list = points
        return ZStack {
            RoundedRectangle(cornerRadius: 4).fill(Surface.canvas)
            Path { p in
                for i in 1..<4 {
                    let x = size.width * Double(i) / 4, y = size.height * Double(i) / 4
                    p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: size.height))
                    p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: size.width, y: y))
                }
                p.move(to: CGPoint(x: 0, y: size.height)); p.addLine(to: CGPoint(x: size.width, y: 0))
            }.stroke(.primary.opacity(0.08))
            ForEach(Channel.allCases.filter { $0 != channel && !curves[keyPath: $0.path].isEmpty }) { other in
                line(curves[keyPath: other.path], size).stroke(other.color.opacity(0.35), lineWidth: 1)
            }
            line(list, size).stroke(channel.color, lineWidth: 1.5)
            ForEach(list.indices, id: \.self) { i in
                Circle().fill(i == held ? channel.color : Surface.panel).overlay(Circle().strokeBorder(channel.color, lineWidth: 1.5))
                    .frame(width: 8, height: 8).position(place(list[i]))
            }
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { drag in move(drag, size) }
            .onEnded { _ in held = nil; onEnd() })
        .simultaneousGesture(SpatialTapGesture(count: 2).onEnded { tap in
            guard let i = nearest(tap.location, size), list.count > 2, i > 0, i < list.count - 1 else { return }
            var next = list
            next.remove(at: i)
            set(next)
            onEnd()
        })
        .help("Click to add a point, drag to bend, double-click a point to remove it")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(channel.name) curve")
        .accessibilityValue(curves[keyPath: channel.path].isEmpty ? "straight" : "\(list.count) points")
    }

    private func line(_ list: [CurvePoint], _ size: CGSize) -> Path {
        let curve = MonotoneCurve(list)
        return Path { p in
            for i in 0...96 {
                let x = Double(i) / 96, at = CGPoint(x: x * size.width, y: (1 - curve.value(at: x)) * size.height)
                if i == 0 { p.move(to: at) } else { p.addLine(to: at) }
            }
        }
    }

    private func nearest(_ at: CGPoint, _ size: CGSize) -> Int? {
        let list = points
        func distance(_ i: Int) -> Double { hypot(list[i].x * size.width - at.x, (1 - list[i].y) * size.height - at.y) }
        return list.indices.min { distance($0) < distance($1) }.flatMap { distance($0) < 12 ? $0 : nil }
    }

    private func move(_ drag: DragGesture.Value, _ size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        var list = points
        let x = min(1, max(0, drag.location.x / size.width)), y = min(1, max(0, 1 - drag.location.y / size.height))
        if held == nil {
            if let hit = nearest(drag.startLocation, size) {
                held = hit
            } else if list.count < ColorCurves.maxPoints, hypot(drag.translation.width, drag.translation.height) < 4 {
                let i = list.firstIndex { $0.x > x } ?? list.count
                // On the line, so adding a point changes nothing until it is moved.
                list.insert(CurvePoint(x, MonotoneCurve(list).value(at: x)), at: i)
                held = i
                set(list)
                return
            }
        }
        guard let i = held, list.indices.contains(i), hypot(drag.translation.width, drag.translation.height) >= 2 else { return }
        // Points keep their order.
        let low = i == 0 ? 0 : list[i - 1].x + 0.01, high = i == list.count - 1 ? 1 : list[i + 1].x - 0.01
        list[i] = CurvePoint(min(max(x, low), max(low, high)), y)
        set(list)
    }

    private func set(_ list: [CurvePoint]) { onChange(channel.path, list) }
}
