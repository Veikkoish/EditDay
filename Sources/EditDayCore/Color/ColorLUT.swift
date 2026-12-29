import Foundation

/// A LUT as used in a grade: the table is a file in the project, so a project never depends on where it was imported from.
/// Rec.709 display values in and out, like everything else in a grade. A LUT made for log footage expects log footage.
public struct AppliedLUT: Codable, Sendable, Equatable {
    public var name: String
    /// Inside the project, `assets/luts/<hash of the file>.cube`.
    public var file: String
    /// 0...1.
    public var amount: Double

    public init(name: String, file: String, amount: Double = 1) { self.name = name; self.file = file; self.amount = amount }

    public var isIdentity: Bool { !(amount >= 1e-6) }
    public var clamped: AppliedLUT { AppliedLUT(name: name, file: file, amount: ColorAdjust.clamp(amount, 0...1)) }

    enum CodingKeys: String, CodingKey, CaseIterable { case name, file, amount }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(name: try c.decodeIfPresent(String.self, forKey: .name) ?? "LUT", file: try c.decodeIfPresent(String.self, forKey: .file) ?? "",
                  amount: try c.decodeIfPresent(Double.self, forKey: .amount) ?? 1)
    }
}

/// The table of a `.cube` file. Values between its points are mixed linearly, along one axis (1D) or three (3D), as
/// `CIColorCube` does.
public struct ColorLUT: Sendable, Equatable {
    /// Names its content: tables with one id are the same.
    public let id: String
    /// Points a side.
    public let size: Int
    /// Three curves instead of a cube.
    public let isCurves: Bool
    /// The input values of the first and last point.
    public let low: SIMD3<Float>, high: SIMD3<Float>
    /// Red fastest.
    let values: [SIMD3<Float>]

    init(id: String, size: Int, isCurves: Bool, low: SIMD3<Float>, high: SIMD3<Float>, values: [SIMD3<Float>]) {
        self.id = id; self.size = size; self.isCurves = isCurves; self.low = low; self.high = high; self.values = values
    }

    public static func == (a: ColorLUT, b: ColorLUT) -> Bool { a.id == b.id }

    /// What it makes of a colour, 0...1.
    public func value(at p: SIMD3<Float>) -> SIMD3<Float> {
        let top = Float(size - 1)
        let at = (((p - low) / (high - low)) * top).clamped(lowerBound: .zero, upperBound: SIMD3(repeating: top))
        let from = at.rounded(.down), t = at - from
        let r = Int(from.x), g = Int(from.y), b = Int(from.z)
        let r1 = min(r + 1, size - 1), g1 = min(g + 1, size - 1), b1 = min(b + 1, size - 1)
        let out: SIMD3<Float>
        if isCurves {
            out = SIMD3(values[r].x + (values[r1].x - values[r].x) * t.x, values[g].y + (values[g1].y - values[g].y) * t.y,
                        values[b].z + (values[b1].z - values[b].z) * t.z)
        } else {
            func edge(_ g: Int, _ b: Int) -> SIMD3<Float> {
                let row = size * (g + size * b)
                return values[row + r] + (values[row + r1] - values[row + r]) * t.x
            }
            let near = edge(g, b) + (edge(g1, b) - edge(g, b)) * t.y, far = edge(g, b1) + (edge(g1, b1) - edge(g, b1)) * t.y
            out = near + (far - near) * t.z
        }
        return out.clamped(lowerBound: .zero, upperBound: .one)
    }

    /// `value(at:)` at `amount`, 0...1.
    func apply(_ p: inout SIMD3<Float>, amount: Float) {
        let input = p.clamped(lowerBound: .zero, upperBound: .one)
        p = input + (value(at: input) - input) * amount
    }
}

/// Tables by the `file` of the `AppliedLUT` they belong to. One that is not here could not be read, and is not drawn.
public typealias LUTSet = [String: ColorLUT]

extension ColorAdjust {
    /// The files of its LUTs, those of the looks in it included.
    public var lutFiles: Set<String> { Set([lut?.file].compactMap { $0 }).union(look?.grade.lutFiles ?? []) }

    /// Its LUTs, those of the looks in it included.
    public var allLUTs: [AppliedLUT] { [lut].compactMap { $0 } + (look?.grade.allLUTs ?? []) }

    /// Without the LUTs that `luts` has no table for, and those at 0%.
    func drawable(_ luts: LUTSet) -> ColorAdjust {
        var out = self
        if let lut, lut.isIdentity || luts[lut.file] == nil { out.lut = nil }
        if let look, !look.grade.lutFiles.isEmpty { out.look = AppliedLook(name: look.name, amount: look.amount, grade: look.grade.drawable(luts)) }
        return out
    }
}

extension Project {
    /// Every LUT a grade of this project uses.
    public var allLUTs: [AppliedLUT] {
        ([grade] + cuts.map(\.adjust) + cutaways.map(\.adjust)).flatMap { $0?.allLUTs ?? [] }
    }
}
