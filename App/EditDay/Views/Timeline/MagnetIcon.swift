import SwiftUI

/// Horseshoe magnet glyph (SF Symbols has no magnet). Tints with the foreground style; the pole tips are drawn lighter.
struct MagnetIcon: View {
    var body: some View {
        Canvas { context, size in
            let w = size.width, h = size.height, line: CGFloat = 3.2
            var body = Path()
            body.move(to: CGPoint(x: line / 2, y: h * 0.55))
            body.addArc(center: CGPoint(x: w / 2, y: h * 0.45), radius: w / 2 - line / 2,
                        startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
            body.addLine(to: CGPoint(x: w - line / 2, y: h * 0.55))
            context.stroke(body, with: .foreground, style: StrokeStyle(lineWidth: line))
            for x in [0, w - line] {
                context.fill(Path(CGRect(x: x, y: h * 0.62, width: line, height: h * 0.3)),
                             with: .foreground)
            }
        }
        .frame(width: 12, height: 13)
    }
}
