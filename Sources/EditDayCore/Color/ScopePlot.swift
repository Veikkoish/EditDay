import Foundation

public enum ScopeKind: String, CaseIterable, Identifiable, Sendable, Codable {
    case waveform = "Waveform", parade = "Parade", vectorscope = "Vectorscope", histogram = "Histogram"
    public var id: String { rawValue }
}

/// Draws scopes from a small frame into 8-bit RGBA with a clear background. Pure; the app only shows the picture.
public struct ScopePlot: Sendable {
    public let width: Int, height: Int
    public private(set) var rgba: [UInt8]

    public init(_ kind: ScopeKind, rgba source: [UInt8], width w: Int, height h: Int) {
        switch kind {
        case .waveform: (width, height) = (max(1, min(w, 256)), 128)  // a column per column, so none stay empty
        case .parade: (width, height) = (192, 128)
        case .vectorscope: (width, height) = (160, 160)
        case .histogram: (width, height) = (128, 96)
        }
        let columns = width, rows = height, count = min(source.count / 4, w * h)
        var out = [UInt8](repeating: 0, count: columns * rows * 4)
        guard count > 0, w > 0 else { rgba = out; return }
        // Counts per output pixel, one plane per channel.
        var planes = [Int32](repeating: 0, count: columns * rows * 3)
        source.withUnsafeBufferPointer { p in
            planes.withUnsafeMutableBufferPointer { q in
                switch kind {
                case .waveform:
                    for i in 0..<count {
                        let y = (54 * Int(p[i * 4]) + 183 * Int(p[i * 4 + 1]) + 19 * Int(p[i * 4 + 2])) >> 8
                        q[((rows - 1 - y * (rows - 1) / 255) * columns + (i % w) * columns / w) * 3] += 1
                    }
                case .parade:
                    let third = columns / 3
                    for i in 0..<count {
                        let x = (i % w) * (third - 2) / w
                        for c in 0..<3 {
                            q[((rows - 1 - Int(p[i * 4 + c]) * (rows - 1) / 255) * columns + third * c + x) * 3 + c] += 1
                        }
                    }
                case .vectorscope:
                    for i in 0..<count {
                        let (x, y) = Self.chroma(Double(p[i * 4]) / 255, Double(p[i * 4 + 1]) / 255, Double(p[i * 4 + 2]) / 255)
                        let column = min(columns - 1, max(0, Int((0.5 + x) * Double(columns)))), row = min(rows - 1, max(0, Int((0.5 - y) * Double(rows))))
                        q[(row * columns + column) * 3] += 1
                    }
                case .histogram:
                    for i in 0..<count { for c in 0..<3 { q[Int(p[i * 4 + c]) / 2 * 3 + c] += 1 } }
                }
            }
        }
        if kind == .histogram {
            // The ends can hold most of the picture; scale by the inside so the shape stays readable.
            let peak = max(1, (6..<(columns - 2) * 3).map { planes[$0] }.max() ?? 1)
            for x in 0..<columns {
                for c in 0..<3 {
                    let top = min(rows, Int(planes[x * 3 + c]) * (rows - 4) / Int(peak))
                    for y in 0..<top { let at = ((rows - 1 - y) * columns + x) * 4; out[at + c] = 200; out[at + 3] = 200 }
                }
            }
        } else {
            let gain = 26.0 * Double(columns * rows) / Double(count) / (kind == .parade ? 1.4 : kind == .vectorscope ? 0.9 : 2)
            for i in 0..<(columns * rows) {
                if kind == .parade {
                    var alpha: UInt8 = 0
                    for c in 0..<3 where planes[i * 3 + c] > 0 {
                        let v = UInt8(min(235, 50 + Double(planes[i * 3 + c]) * gain))
                        out[i * 4 + c] = v; alpha = max(alpha, v)
                    }
                    out[i * 4 + 3] = alpha
                } else if planes[i * 3] > 0 {
                    let v = UInt8(min(230, 50 + Double(planes[i * 3]) * gain))
                    out[i * 4] = v; out[i * 4 + 1] = v; out[i * 4 + 2] = v; out[i * 4 + 3] = v
                }
            }
        }
        rgba = out
    }

    /// Rec.709 Cb and Cr, each -0.5...0.5.
    public static func chroma(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double) {
        let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
        return ((b - y) / 1.8556, (r - y) / 1.5748)
    }

    /// Where a hue sits on the vectorscope and the wheels: degrees counterclockwise from the right.
    public static func angle(hue: Double) -> Double {
        // Red points up and slightly left, as on every vectorscope.
        hue + 103
    }
}
