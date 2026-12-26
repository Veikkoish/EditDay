import EditDayCore
import SwiftUI

/// The whole picture with what the camera sees as a draggable frame, the path between its stops, and the marks.
struct PictureMap: View {
    let picture: CGImage
    let view: CameraView
    let frameAspect: Double
    let stops: [CameraStop]
    let localTime: Double?
    let canLook: Bool
    let marks: [PictureHighlight]
    /// The moment `picture` shows, on the marks' clock.
    let marksTime: Double
    @Binding var selectedMark: String?
    let seek: (Double) -> Void
    /// The whole drag so far, in fractions of the picture.
    let look: (CGSize) -> Void
    let endLook: () -> Void
    let moveMark: (String, (PictureHighlight) -> PictureHighlight) -> Void
    let endMark: () -> Void

    private static let margin = 12.0, dot = 16.0

    /// A wide picture needs less room (at the inspector's narrowest); a tall one is capped.
    private var height: Double { min(208, max(120, 236 / aspect + 2 * Self.margin)) }

    private var aspect: Double { Double(picture.width) / Double(max(1, picture.height)) }

    var body: some View {
        GeometryReader { geo in
            let size = fit(in: geo.size)
            ZStack {
                Surface.canvas
                ZStack(alignment: .topLeading) {
                    Image(decorative: picture, scale: 1).resizable().frame(width: size.width, height: size.height)
                    ForEach(marks) { MarkShape(mark: $0, time: marksTime, size: size, selected: $0.id == selectedMark) }
                    path(size)
                    frame(size)
                    if let mark = marks.first(where: { $0.id == selectedMark }), mark.isPlaced { handle(mark, size: size) }
                    dots(size)
                }
                .frame(width: size.width, height: size.height)
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture().onEnded { pick(at: $0.location, size: size) })
            }
        }
        .frame(height: height)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Picture with the camera frame")
    }

    private func fit(in area: CGSize) -> CGSize {
        let w = max(1, area.width - 2 * Self.margin), h = height - 2 * Self.margin
        return aspect > w / h ? CGSize(width: w, height: w / aspect) : CGSize(width: h * aspect, height: h)
    }

    // MARK: - Camera

    private func frame(_ size: CGSize) -> some View {
        let seen = view.visible(pictureAspect: aspect, frameAspect: frameAspect)
        let w = seen.width * size.width, h = seen.height * size.height
        // The picture turns clockwise under the camera, so the frame turns the other way over the picture.
        return Rectangle()
            .fill(Color.white.opacity(0.08))
            .overlay(Rectangle().strokeBorder(Color.black.opacity(0.5), lineWidth: 3))
            .overlay(Rectangle().strokeBorder(Color.yellow, lineWidth: 1.5))
            .frame(width: w, height: h)
            // Close up the frame gets tiny; it stays easy to grab.
            .frame(width: max(w, 24), height: max(h, 24))
            .contentShape(Rectangle())
            .rotationEffect(.degrees(-view.rotation))
            .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .onChanged { look(fraction($0.translation, size)) }
                .onEnded { _ in endLook() })
            .allowsHitTesting(canLook)
            .position(x: view.x * size.width, y: view.y * size.height)
            .help(canLook ? "Drag to choose where the camera looks" : "Move the playhead onto the clip to change the camera")
            .accessibilityLabel("Camera frame")
    }

    @ViewBuilder private func path(_ size: CGSize) -> some View {
        if stops.count > 1 {
            let line = Path { $0.addLines(stops.map { point($0.view, size) }) }
            ZStack {
                line.stroke(Color.black.opacity(0.5), lineWidth: 3)
                line.stroke(Color.yellow, lineWidth: 1)
            }
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder private func dots(_ size: CGSize) -> some View {
        if stops.count > 1 {
            let points = Self.spread(stops.map { point($0.view, size) })
            ForEach(stops.indices, id: \.self) { i in
                let stop = stops[i]
                let current = localTime.map { $0 >= stop.time - 0.02 && $0 <= stop.time + stop.hold + 0.02 } ?? false
                Button { seek(stop.time) } label: {
                    Text("\(i + 1)").font(.system(size: 9, weight: .semibold).monospacedDigit())
                        .foregroundStyle(current ? .black : .white)
                        .frame(width: Self.dot, height: Self.dot)
                        .background(current ? Color.yellow : Color.black.opacity(0.75), in: Circle())
                        .overlay(Circle().strokeBorder(Color.yellow, lineWidth: 1))
                }
                .buttonStyle(.plain)
                // The camera is already here: let the frame below take the drag.
                .allowsHitTesting(!current)
                .position(points[i])
                .help("Go to camera stop \(i + 1)")
                .accessibilityLabel("Camera stop \(i + 1)")
            }
        }
    }

    /// Dots on the same place (a pure zoom) sit side by side.
    private static func spread(_ points: [CGPoint]) -> [CGPoint] {
        points.reduce(into: []) { out, point in
            var p = point
            while out.contains(where: { hypot($0.x - p.x, $0.y - p.y) < dot }) { p.x += dot }
            out.append(p)
        }
    }

    /// Where the render really looks: it keeps the camera on the picture.
    private func point(_ view: CameraView, _ size: CGSize) -> CGPoint {
        let seen = view.clamped(pictureAspect: aspect, frameAspect: frameAspect)
        return CGPoint(x: seen.x * size.width, y: seen.y * size.height)
    }

    // MARK: - Marks

    private func handle(_ mark: PictureHighlight, size: CGSize) -> some View {
        let box = CGRect(x: mark.rect.x * size.width, y: mark.rect.y * size.height,
                         width: mark.rect.width * size.width, height: mark.rect.height * size.height)
        return ZStack {
            Color.clear.contentShape(Rectangle())
                .frame(width: max(12, box.width), height: max(12, box.height))
                .gesture(drag(mark.id, size) { $0.moved(dx: $1.width, dy: $1.height) })
                .position(x: box.midX, y: box.midY)
                .help("Drag to move this highlight")
                .accessibilityLabel("\(mark.shape.title) highlight")
            Circle().fill(.white).overlay(Circle().strokeBorder(.black.opacity(0.5), lineWidth: 1))
                .frame(width: 8, height: 8)
                .contentShape(Rectangle().inset(by: -6))
                .gesture(drag(mark.id, size) { $0.resized(dx: $1.width, dy: $1.height) })
                .position(x: box.maxX, y: box.maxY)
                .help("Drag to resize this highlight")
                .accessibilityLabel("Resize highlight")
        }
    }

    private func drag(_ id: String, _ size: CGSize,
                      _ change: @escaping (PictureHighlight, CGSize) -> PictureHighlight) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .global)
            .onChanged { value in
                let shift = fraction(value.translation, size)
                moveMark(id) { change($0, shift) }
            }
            .onEnded { _ in endMark() }
    }

    /// A click takes the smallest mark under it, or lets go of the selected one.
    private func pick(at point: CGPoint, size: CGSize) {
        selectedMark = marks.filter {
            let box = $0.box(at: marksTime)
            return CGRect(x: box.x * size.width, y: box.y * size.height, width: box.width * size.width,
                          height: box.height * size.height).insetBy(dx: -4, dy: -4).contains(point)
        }
        .min { $0.rect.width * $0.rect.height < $1.rect.width * $1.rect.height }?.id
    }

    private func fraction(_ shift: CGSize, _ size: CGSize) -> CGSize {
        CGSize(width: shift.width / max(1, size.width), height: shift.height / max(1, size.height))
    }
}

/// One mark as the render draws it, but always complete.
private struct MarkShape: View {
    let mark: PictureHighlight
    let time: Double
    let size: CGSize
    let selected: Bool

    var body: some View {
        let place = mark.box(at: time)
        let box = CGRect(x: place.x * size.width, y: place.y * size.height, width: place.width * size.width, height: place.height * size.height)
        let r = min(box.width, box.height) * 0.15, corner = CGSize(width: r, height: r)
        ZStack {
            switch mark.shape {
            case .ellipse: Ellipse().path(in: box).stroke(color, lineWidth: 2)
            case .box: RoundedRectangle(cornerSize: corner).path(in: box).stroke(color, lineWidth: 2)
            case .underline:
                Path { $0.move(to: CGPoint(x: box.minX, y: box.maxY)); $0.addLine(to: CGPoint(x: box.maxX, y: box.maxY)) }
                    .stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round))
            case .spotlight:
                Path { $0.addRect(CGRect(origin: .zero, size: size)); $0.addRoundedRect(in: box, cornerSize: corner) }
                    .fill(Color.black.opacity(selected ? 0.5 : 0.25), style: FillStyle(eoFill: true))
            }
            if selected {
                Rectangle().path(in: box).stroke(Color.white, style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
            }
        }
        .frame(width: size.width, height: size.height)
        .allowsHitTesting(false)
    }

    private var color: Color { mark.swiftUIColor }
}

extension PictureHighlight {
    /// It stays at its place as a plain box, so it can be dragged. One that follows, or has an outline of its own, only
    /// changes size here.
    var isPlaced: Bool { path == nil && points == nil && grow == nil }

    /// The mark's color as picked for the video, not a UI color.
    var swiftUIColor: Color {
        let (r, g, b) = rgb ?? (1, 0.62, 0.04)
        return Color(.sRGB, red: r, green: g, blue: b)
    }
}
