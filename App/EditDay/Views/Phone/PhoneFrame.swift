import AVFoundation
import EditDayCore
import SwiftUI

/// What fills the video box: the live player, or a still frame (snapshots).
enum PhoneVideoSource {
    case player(AVPlayer)
    case still(CGImage)
    case empty

    @MainActor @ViewBuilder var view: some View {
        switch self {
        case .player(let player): PlayerLayerView(player: player)
        case .still(let image): Image(decorative: image, scale: 1).resizable()
        case .empty: Color(white: 0.06)
        }
    }
}

/// A natively drawn phone showing the video the way one social app displays it.
struct PhoneFrame: View {
    let mode: PreviewMode
    let platform: Platform?
    let video: PhoneVideoSource
    var showSafeZones: Bool
    /// CANVAS-normalized frame of the caption on screen now.
    var captionRect: NormalizedRect?
    /// CANVAS-normalized frames of graphics on screen now; any under platform UI get a red outline.
    var graphicRects: [NormalizedRect] = []
    var title: String
    var overlay: ((CGSize) -> AnyView)? = nil

    static let screenAspect = 9.0 / 19.5

    var body: some View {
        GeometryReader { geo in
            let bezel = 0.0168
            let h = min(geo.size.height, geo.size.width / (Self.screenAspect * (1 - 2 * bezel) + 2 * bezel))
            let border = h * bezel
            let screenH = h - 2 * border
            let size = CGSize(width: screenH * Self.screenAspect, height: screenH)
            let radius = size.width * 0.13
            screen(size)
                .frame(width: size.width, height: size.height)
                .background(.black)
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay(alignment: .top) {
                    Capsule().fill(.black)
                        .frame(width: size.width * 0.31, height: size.width * 0.09)
                        .padding(.top, size.width * 0.028)
                }
                .padding(border)
                .background(Color(white: 0.09), in: RoundedRectangle(cornerRadius: radius + border, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: radius + border, style: .continuous)
                    .strokeBorder(Color(white: 0.35), lineWidth: 1))
                .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    private func screen(_ size: CGSize) -> some View {
        let box: NormalizedRect
        let frame: NormalizedRect
        if let platform {
            box = platform.video.rect
            frame = platform.videoFrame()
        } else {
            let h = size.width * 16 / 9 / size.height
            box = NormalizedRect(x: 0, y: (1 - h) / 2, width: 1, height: h)
            frame = box
        }
        let boxRect = scaled(box, size), videoRect = scaled(frame, size)
        return ZStack(alignment: .topLeading) {
            Color.black
            ZStack(alignment: .topLeading) {
                Color.clear
                videoView
                    .frame(width: videoRect.width, height: videoRect.height)
                    .offset(x: videoRect.minX - boxRect.minX, y: videoRect.minY - boxRect.minY)
            }
            .frame(width: boxRect.width, height: boxRect.height, alignment: .topLeading)
            .clipped()
            .offset(x: boxRect.minX, y: boxRect.minY)

            ZStack(alignment: .topLeading) {
                if let platform {
                    if showSafeZones {
                        SafeZoneShading(platform: platform, size: size)
                            .transition(.opacity)
                    }
                    PlatformOverlay(platform: platform, size: size, title: title)
                        .id(platform.id)
                        .transition(.opacity)
                    if showSafeZones {
                        ForEach(Array(graphicRects.enumerated()), id: \.offset) { _, r in
                            if platform.safeZoneFinding(for: r).isViolation {
                                CaptionOutline(platform: platform, size: size, captionRect: r)
                                    .accessibilityLabel("Graphic under \(platform.name) buttons")
                                    .accessibilityIdentifier("graphic-obscured")
                            }
                        }
                    }
                    if showSafeZones, let captionRect {
                        CaptionOutline(platform: platform, size: size, captionRect: captionRect)
                            .transition(.opacity)
                    }
                }
            }
            .animation(.easeInOut(duration: 0.25), value: mode)
            .animation(.easeInOut(duration: 0.2), value: showSafeZones)
            .allowsHitTesting(false)
            if let overlay {
                ZStack(alignment: .topLeading) {
                    Color.clear.allowsHitTesting(false)
                    overlay(videoRect.size)
                        .frame(width: videoRect.width, height: videoRect.height)
                        .offset(x: videoRect.minX - boxRect.minX, y: videoRect.minY - boxRect.minY)
                }
                .frame(width: boxRect.width, height: boxRect.height, alignment: .topLeading)
                .contentShape(Rectangle()).clipped()
                .offset(x: boxRect.minX, y: boxRect.minY)
            }
        }
    }

    private var videoView: some View { video.view }
}

/// The video alone, for shapes no phone app shows full screen.
struct PlainFrame: View {
    let aspect: Double
    let video: PhoneVideoSource
    var overlay: ((CGSize) -> AnyView)? = nil

    var body: some View {
        GeometryReader { geo in
            let width = min(geo.size.width, geo.size.height * aspect), size = CGSize(width: width, height: width / aspect)
            ZStack {
                video.view
                if let overlay { overlay(size).clipped() }
            }
            .frame(width: size.width, height: size.height)
            .overlay(Rectangle().strokeBorder(Surface.line, lineWidth: 1))
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }
}

/// Shades what falls outside the platform's safe zone. Drawn below the platform UI.
struct SafeZoneShading: View {
    let platform: Platform
    let size: CGSize

    var body: some View {
        let safe = scaled(platform.screenRect(fromCanvas: platform.safeZone), size)
        ZStack(alignment: .topLeading) {
            Path { p in
                p.addRect(CGRect(origin: .zero, size: size))
                p.addRect(safe)
            }
            .fill(Color.red.opacity(0.22), style: FillStyle(eoFill: true))
            Path { $0.addRect(safe) }
                .stroke(Color.yellow.opacity(0.9), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        }
        .frame(width: size.width, height: size.height)
    }
}

/// Outlines the caption on screen (red when it leaves the safe zone or runs under the action column).
struct CaptionOutline: View {
    let platform: Platform
    let size: CGSize
    let captionRect: NormalizedRect

    var body: some View {
        let bad = platform.safeZoneFinding(for: captionRect).isViolation
        let frame = scaled(platform.screenRect(fromCanvas: captionRect), size).insetBy(dx: -2, dy: -2)
        Path { $0.addRect(frame) }
            .stroke(bad ? Color.red : Color.green.opacity(0.8), lineWidth: bad ? 2 : 1)
            .frame(width: size.width, height: size.height)
    }
}

private func scaled(_ r: NormalizedRect, _ size: CGSize) -> CGRect {
    CGRect(x: r.x * size.width, y: r.y * size.height, width: r.width * size.width, height: r.height * size.height)
}
