import Foundation

/// What a `ColorAdjust` does to a pixel, on display-referred Rec.709 values (0...1), baked into a colour cube so every
/// grade costs the same to draw. Order: white balance and exposure, wheels, contrast, tone, curves (all per channel),
/// then saturation, then the LUT, then the look. Pure, so preview, export, stills and tests agree.
public enum GradeMath {
    public static let cubeSize = 33

    /// Points a side of the cube for a grade. A LUT's own points must be among them, or its colours would be mixed twice:
    /// 65 has those of 17, 33 and 65; other sizes get the largest cube that has theirs.
    static func cubeSize(for grade: ColorAdjust, luts: LUTSet) -> Int {
        guard let lut = grade.allLUTs.lazy.compactMap({ luts[$0.file] }).first else { return cubeSize }
        return lut.isCurves ? 65 : max(1, 64 / (lut.size - 1)) * (lut.size - 1) + 1
    }
    static let luma: (Float, Float, Float) = (0.2126, 0.7152, 0.0722)
    static let pivot = 0.42

    /// White balance as linear gains that keep the brightness of a grey.
    static func balance(temperature t: Double, tint: Double) -> (Double, Double, Double) {
        let r = pow(2, 0.5 * t), g = pow(2, -0.4 * tint), b = pow(2, -0.6 * t)
        let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
        return (r / y, g / y, b / y)
    }

    /// One channel's response, input and output 0...1. `channel` is 0, 1, 2 for red, green, blue.
    public static func tone(_ a: ColorAdjust, channel: Int) -> @Sendable (Double) -> Double {
        func pick(_ v: (Double, Double, Double)) -> Double { channel == 0 ? v.0 : channel == 1 ? v.1 : v.2 }
        let linear = pow(2, a.exposure) * pick(balance(temperature: a.temperature, tint: a.tint))
        let peak = pow(linear, 1 / 2.2) * pow(2, 0.6 * pick(a.gain.push) + 0.6 * a.gain.level)
        let lift = 0.2 * pick(a.lift.push) + 0.25 * a.lift.level
        let power = pow(2, -(0.8 * pick(a.gamma.push) + 0.9 * a.gamma.level))
        let contrast = a.contrast, (shadows, highlights, blacks, whites) = (a.shadows, a.highlights, a.blacks, a.whites)
        let own = [a.curves.red, a.curves.green, a.curves.blue][channel]
        let ownCurve = own.isEmpty ? nil : MonotoneCurve(own), master = a.curves.master.isEmpty ? nil : MonotoneCurve(a.curves.master)
        return { input in
            var x = shoulder(input * peak, peak: peak)
            x += lift * (1 - x)
            x = min(max(x, 0), 1)
            if power != 1 { x = pow(x, power) }
            if contrast > 0 {
                // Steeper at the pivot, black and white stay put.
                let k = pow(2, 0.9 * contrast)
                x = x < pivot ? pivot * pow(x / pivot, k) : 1 - (1 - pivot) * pow((1 - x) / (1 - pivot), k)
            } else if contrast < 0 {
                x = pivot + (x - pivot) * (1 + 0.6 * contrast)
            }
            // Bumps in the lower and upper half, then moves of the ends. Each step alone keeps tones in order at any
            // setting; added up in one step they would not (shadows down with blacks up).
            var y = 1 - x
            x += shadows * (shadows > 0 ? 1.4 : 0.95) * x * y * y * y + highlights * (highlights < 0 ? 1.4 : 0.95) * x * x * x * y
            x = min(max(x, 0), 1)
            y = 1 - x
            x += 0.15 * blacks * pow(y, 6) + 0.15 * whites * pow(x, 6)
            x = min(max(x, 0), 1)
            if let master { x = master.value(at: x) }
            if let ownCurve { x = ownCurve.value(at: x) }
            return min(max(x, 0), 1)
        }
    }

    /// Bends values that a gain pushed past white back under it instead of clipping them; straight below the knee.
    static func shoulder(_ x: Double, peak: Double) -> Double {
        let knee = 0.6
        guard peak > 1, x > knee else { return x }
        let slope = (peak - knee) / (1 - knee), t = min(1, (x - knee) / (peak - knee))
        return knee + (1 - knee) * (1 - pow(1 - t, slope))
    }

    /// The grade's cube: RGBA floats, red fastest, as `CIColorCube` wants them. Nil when it changes no colour.
    /// LUTs without a table in `luts` are left out.
    public static func cube(_ raw: ColorAdjust, luts: LUTSet = [:]) -> (data: Data, size: Int)? {
        let a = raw.clamped.drawable(luts)
        guard a.changesColor else { return nil }
        let n = cubeSize(for: a, luts: luts)
        let base = (0..<3).map { c in
            let f = tone(a, channel: c)
            return (0..<n).map { Float(f(Double($0) / Double(n - 1))) }
        }
        let saturation = Float(1 + a.saturation), vibrance = Float(a.vibrance)
        let lut = a.lut.flatMap { luts[$0.file] }, lutAmount = Float(a.lut?.amount ?? 0)
        let look = a.look.flatMap { $0.isIdentity ? nil : LookTables($0, luts) }
        var data = Data(count: n * n * n * 16)
        data.withUnsafeMutableBytes { raw in
            guard let start = raw.bindMemory(to: Float.self).baseAddress else { return }
            nonisolated(unsafe) let out = start
            DispatchQueue.concurrentPerform(iterations: n) { blue in
                var i = blue * n * n * 4
                let b = base[2][blue]
                for green in 0..<n {
                    let g = base[1][green]
                    for red in 0..<n {
                        var p = SIMD3<Float>(base[0][red], g, b)
                        saturate(&p, saturation, vibrance)
                        lut?.apply(&p, amount: lutAmount)
                        look?.apply(&p)
                        out[i] = min(max(p.x, 0), 1); out[i + 1] = min(max(p.y, 0), 1); out[i + 2] = min(max(p.z, 0), 1)
                        out[i + 3] = 1
                        i += 4
                    }
                }
            }
        }
        return (data, n)
    }

    @inline(__always)
    static func saturate(_ p: inout SIMD3<Float>, _ saturation: Float, _ vibrance: Float) {
        guard saturation != 1 || vibrance != 0 else { return }
        let y = p.x * luma.0 + p.y * luma.1 + p.z * luma.2
        var k = saturation
        if vibrance != 0 {
            let spread = max(p.x, p.y, p.z) - min(p.x, p.y, p.z)
            k *= 1 + vibrance * (1 - spread) * (1 - spread)
        }
        p = SIMD3(y + (p.x - y) * k, y + (p.y - y) * k, y + (p.z - y) * k)
    }

    /// The grade of a single pixel, for tests and analysis.
    public static func apply(_ raw: ColorAdjust, to rgb: SIMD3<Double>, luts: LUTSet = [:]) -> SIMD3<Double> {
        let a = raw.clamped.drawable(luts)
        func f(_ c: Int) -> Float { Float(tone(a, channel: c)(min(max(rgb[c], 0), 1))) }
        var p = SIMD3<Float>(f(0), f(1), f(2))
        saturate(&p, Float(1 + a.saturation), Float(a.vibrance))
        if let used = a.lut, let lut = luts[used.file] { lut.apply(&p, amount: Float(used.amount)) }
        if let look = a.look, !look.isIdentity { LookTables(look, luts).apply(&p) }
        return SIMD3(Double(min(max(p.x, 0), 1)), Double(min(max(p.y, 0), 1)), Double(min(max(p.z, 0), 1)))
    }

    /// A look's channel responses as tables, since its input is already graded and lies between cube nodes.
    struct LookTables: Sendable {
        let r: [Float], g: [Float], b: [Float]
        let saturation: Float, vibrance: Float, amount: Float
        let lut: ColorLUT?, lutAmount: Float
        /// The look this one was made from, if any (an array only because a struct cannot hold itself).
        let under: [LookTables]
        static let count = 256

        init(_ look: AppliedLook, _ luts: LUTSet) {
            let a = look.grade.clamped
            func table(_ c: Int) -> [Float] {
                let f = tone(a, channel: c)
                return (0...Self.count).map { Float(f(Double($0) / Double(Self.count))) }
            }
            r = table(0); g = table(1); b = table(2)
            saturation = Float(1 + a.saturation); vibrance = Float(a.vibrance); amount = Float(look.amount)
            lut = a.lut.flatMap { luts[$0.file] }; lutAmount = Float(a.lut?.amount ?? 0)
            under = a.look.flatMap { $0.isIdentity ? nil : [LookTables($0, luts)] } ?? []
        }

        @inline(__always)
        private func value(_ table: [Float], _ x: Float) -> Float {
            let at = min(max(x, 0), 1) * Float(Self.count), i = min(Int(at), Self.count - 1), t = at - Float(i)
            return table[i] + (table[i + 1] - table[i]) * t
        }

        @inline(__always)
        func apply(_ p: inout SIMD3<Float>) {
            var q = SIMD3(value(r, p.x), value(g, p.y), value(b, p.z))
            saturate(&q, saturation, vibrance)
            lut?.apply(&q, amount: lutAmount)
            if !under.isEmpty { under[0].apply(&q) }
            p = SIMD3(p.x + (q.x - p.x) * amount, p.y + (q.y - p.y) * amount, p.z + (q.z - p.z) * amount)
        }
    }
}

/// A smooth curve through points that never overshoots them (Fritsch–Carlson), flat outside the first and last.
public struct MonotoneCurve: Sendable {
    let points: [CurvePoint]
    let slopes: [Double]

    public init(_ raw: [CurvePoint]) {
        var p = raw.sorted { $0.x < $1.x }
        if p.isEmpty { p = [CurvePoint(0, 0), CurvePoint(1, 1)] }
        points = p
        guard p.count > 1 else { slopes = [0]; return }
        let d = (1..<p.count).map { (p[$0].y - p[$0 - 1].y) / max(1e-6, p[$0].x - p[$0 - 1].x) }
        var m = p.indices.map { i in i == 0 ? d[0] : i == p.count - 1 ? d[i - 1] : d[i - 1] * d[i] <= 0 ? 0 : (d[i - 1] + d[i]) / 2 }
        for i in d.indices {
            if d[i] == 0 { m[i] = 0; m[i + 1] = 0; continue }
            let a = m[i] / d[i], b = m[i + 1] / d[i], s = a * a + b * b
            if s > 9 { m[i] = 3 / s.squareRoot() * a * d[i]; m[i + 1] = 3 / s.squareRoot() * b * d[i] }
        }
        slopes = m
    }

    public func value(at x: Double) -> Double {
        guard let first = points.first, let last = points.last else { return x }
        if x <= first.x { return first.y }
        if x >= last.x { return last.y }
        let i = max(1, points.firstIndex { $0.x >= x } ?? 1), a = points[i - 1], b = points[i]
        let h = b.x - a.x, t = (x - a.x) / h, t2 = t * t, t3 = t2 * t
        return (2 * t3 - 3 * t2 + 1) * a.y + (t3 - 2 * t2 + t) * h * slopes[i - 1] + (3 * t2 - 2 * t3) * b.y + (t3 - t2) * h * slopes[i]
    }
}
