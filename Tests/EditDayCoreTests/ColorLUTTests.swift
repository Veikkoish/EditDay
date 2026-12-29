import Foundation
import Testing
@testable import EditDayCore

/// `.cube` files made for tests.
enum CubeText {
    /// A cube whose colour at each point is `f` of it, red fastest.
    static func cube(_ n: Int, head: String = "", newline: String = "\n", _ f: (SIMD3<Double>) -> SIMD3<Double>) -> Data {
        var lines = ["TITLE \"test\"", "# a comment", "LUT_3D_SIZE \(n)"] + (head.isEmpty ? [] : [head]) + [""]
        let top = Double(n - 1)
        for b in 0..<n { for g in 0..<n { for r in 0..<n {
            let c = f(SIMD3(Double(r) / top, Double(g) / top, Double(b) / top))
            lines.append("\(c.x) \(c.y) \(c.z)")
        } } }
        return Data(lines.joined(separator: newline).utf8)
    }

    /// Bends and mixes channels, so that a wrong axis or order shows.
    static func odd(_ p: SIMD3<Double>) -> SIMD3<Double> { SIMD3(p.z * p.z, 0.2 + 0.6 * p.x, p.y * (1 - 0.5 * p.x)) }
}

@Suite struct ColorLUTTests {
    private func parse(_ text: String) throws -> ColorLUT { try CubeFile.parse(Data(text.utf8), id: "t") }
    private func problem(_ text: String) -> String {
        do { _ = try parse(text); return "" } catch { return (error as? CubeFile.Problem)?.message ?? "\(error)" }
    }
    static let samples: [SIMD3<Double>] = (0..<200).map { i in
        SIMD3(Double((i * 37) % 101) / 100, Double((i * 61) % 97) / 96, Double((i * 17) % 89) / 88)
    }

    /// Mixed between the eight points around it, written from the definition and not from the code under test.
    static func reference(_ n: Int, _ p: SIMD3<Double>, _ f: (SIMD3<Double>) -> SIMD3<Double>) -> SIMD3<Double> {
        let top = Double(n - 1)
        var out = SIMD3<Double>.zero
        for corner in 0..<8 {
            var weight = 1.0, at = SIMD3<Double>.zero
            for axis in 0..<3 {
                let x = p[axis] * top, low = min(x.rounded(.down), top - 1), upper = corner >> axis & 1 == 1
                weight *= upper ? x - low : 1 - (x - low)
                at[axis] = (low + (upper ? 1 : 0)) / top
            }
            out += f(at) * weight
        }
        return out
    }

    private func far(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double { max(abs(a.x - b.x), abs(a.y - b.y), abs(a.z - b.z)) }

    @Test(arguments: [2, 17, 32, 33, 65]) func mixesLikeTheReference(_ n: Int) throws {
        let lut = try CubeFile.parse(CubeText.cube(n, CubeText.odd), id: "\(n)")
        #expect(lut.size == n && !lut.isCurves)
        for p in Self.samples { #expect(far(SIMD3<Double>(lut.value(at: SIMD3<Float>(p))), Self.reference(n, p, CubeText.odd)) < 1e-5) }
        // Baked, it still has every point of the file.
        var grade = ColorAdjust()
        grade.lut = AppliedLUT(name: "a", file: "f")
        let cube = try #require(GradeMath.cube(grade, luts: ["f": lut]))
        #expect((cube.size - 1) % (n - 1) == 0 && cube.size <= 65 && cube.data.count == cube.size * cube.size * cube.size * 16)
    }

    @Test func theFormatIsReadHoweverItWasSaved() throws {
        let plain = try CubeFile.parse(CubeText.cube(3, CubeText.odd), id: "a")
        for newline in ["\r\n", "\r", "\n\n", "\n \t\n"] {
            #expect(try CubeFile.parse(CubeText.cube(3, newline: newline, CubeText.odd), id: "b").values == plain.values)
        }
        let bom = Data([0xEF, 0xBB, 0xBF]) + CubeText.cube(3, CubeText.odd)
        #expect(try CubeFile.parse(bom, id: "c").values == plain.values)
        // A comment that is not UTF-8, unknown words, tabs, exponents, no line end at the end.
        let odd = Data("# caf".utf8) + Data([0xE9, 0x0A]) + Data("LUT_3D_SIZE\t2 \nMADE_BY someone 3\n0 0 0\n1e0\t0 0\n0 +1 0\n1 1 0\n0 0 1\n1 0 1\n0 1 1\n1 1. 1".utf8)
        #expect(try CubeFile.parse(odd, id: "d").values.last == .one)
        #expect(try CubeFile.parse(odd, id: "d").value(at: SIMD3(0.25, 0.5, 0.75)) == SIMD3(0.25, 0.5, 0.75))
    }

    @Test func curvesAndInputRanges() throws {
        let curves = try parse("LUT_1D_SIZE 3\n0 0 0\n0.25 0.5 0.75\n1 1 1\n")
        #expect(curves.isCurves && curves.value(at: SIMD3(0.25, 0.5, 0.75)) == SIMD3(0.125, 0.5, 0.875))
        let ranged = try CubeFile.parse(CubeText.cube(5, head: "DOMAIN_MIN 0.1 0 -1\nDOMAIN_MAX 0.6 2 1") { $0 }, id: "r")
        #expect(far(SIMD3<Double>(ranged.value(at: SIMD3(0.35, 1, 0))), SIMD3(repeating: 0.5)) < 1e-6)
        #expect(ranged.value(at: SIMD3(0, 0, 0)).x == 0 && ranged.value(at: SIMD3(1, 0, 0)).x == 1)
        let resolve = try CubeFile.parse(CubeText.cube(5, head: "LUT_3D_INPUT_RANGE 0.0 0.5") { $0 }, id: "s")
        #expect(far(SIMD3<Double>(resolve.value(at: SIMD3(0.25, 0.1, 0.9))), SIMD3(0.5, 0.2, 1)) < 1e-6)
    }

    @Test func damagedAndHugeFilesSayWhatIsWrong() throws {
        #expect(problem("").contains("not a .cube file") && problem("\u{0}\u{1}\u{2}PNG").contains("not a .cube file"))
        #expect(problem("LUT_3D_SIZE 2\n0 0 0\n1 1 1").contains("2 of 8"))
        #expect(problem("LUT_1D_SIZE 2\n0 0 0\n1 1 1\n1 1 1").contains("more than the 2"))
        #expect(problem("LUT_3D_SIZE 2000000000").contains("more than 65"))
        #expect(problem("LUT_3D_SIZE 99999999999999999999999").contains("line 1"))
        #expect(problem("LUT_1D_SIZE 1e9").contains("more than 65536"))
        for size in ["0", "-3", "1", "2.5", "x", "", "3 3", "nan"] { #expect(!problem("LUT_3D_SIZE \(size)\n").isEmpty, "\(size)") }
        for row in ["0 0", "0 0 0 0", "0 nan 0", "0 -inf 0", "0 1e300 0", "0,5 0 0", "0 0 0x", "1e6 0 0", "0 0 -"] {
            #expect(problem("LUT_1D_SIZE 2\n\(row)\n1 1 1").contains("line 2"), "\(row)")
        }
        #expect(problem("0 0 0\nLUT_1D_SIZE 2").contains("before the size"))
        #expect(problem("LUT_1D_SIZE 2\nLUT_3D_SIZE 2\n").contains("1D and a 3D"))
        #expect(problem("LUT_3D_SIZE 2\nLUT_3D_SIZE 2\n").contains("twice"))
        #expect(problem("LUT_1D_SIZE 2\nDOMAIN_MIN 1 0 0\n0 0 0\n1 1 1").contains("range"))
        #expect(problem("LUT_1D_SIZE 2\nLUT_IN_VIDEO_RANGE\n0 0 0\n1 1 1").contains("video levels"))
        #expect(throws: CubeFile.Problem.self) { try CubeFile.parse(Data(count: CubeFile.maxBytes + 1), id: "big") }
    }

    /// Correction, LUT, look: each works on what the one before it made.
    @Test func itsPlaceIsBetweenTheCorrectionAndTheLook() throws {
        let lut = try CubeFile.parse(CubeText.cube(33, CubeText.odd), id: "o"), luts = ["f": lut]
        var fix = ColorAdjust(exposure: 0.4, saturation: -0.3), look = ColorAdjust(contrast: 0.5)
        look.saturation = 0.4
        var grade = fix
        grade.lut = AppliedLUT(name: "a", file: "f", amount: 0.5)
        grade.look = AppliedLook(name: "l", grade: look)
        for p in Self.samples.prefix(40) {
            let fixed = GradeMath.apply(fix, to: p), full = SIMD3<Double>(lut.value(at: SIMD3<Float>(fixed)))
            #expect(far(GradeMath.apply(grade, to: p, luts: luts), GradeMath.apply(look, to: (fixed + full) / 2)) < 0.004)
        }
        // A look can have one too, and then its strength is that of the whole look.
        fix.lut = AppliedLUT(name: "a", file: "f")
        var with = ColorAdjust()
        with.look = AppliedLook(name: "saved", amount: 0.5, grade: fix)
        for p in Self.samples.prefix(40) {
            #expect(far(GradeMath.apply(with, to: p, luts: luts), (p + GradeMath.apply(fix, to: p, luts: luts)) / 2) < 0.004)
        }
        #expect(with.lutFiles == ["f"] && !with.isIdentity)
    }

    @Test func oneWithoutATableOrStrengthChangesNothing() throws {
        var grade = ColorAdjust()
        grade.lut = AppliedLUT(name: "a", file: "gone")
        #expect(GradeMath.cube(grade) == nil && GradeMath.apply(grade, to: SIMD3(0.1, 0.5, 0.9)) == GradeMath.apply(ColorAdjust(), to: SIMD3(0.1, 0.5, 0.9)))
        grade.exposure = 0.5
        #expect(GradeMath.cube(grade)?.data == GradeMath.cube(ColorAdjust(exposure: 0.5))?.data)
        grade = ColorAdjust()
        grade.lut = AppliedLUT(name: "a", file: "f", amount: 0)
        #expect(grade.isIdentity)
    }

    @Test func writtenOnlyWhenThereIsOne() throws {
        let old = Data(#"{"exposure":0.5,"look":{"name":"L","amount":1,"grade":{"contrast":0.1}}}"#.utf8)
        var grade = try JSONDecoder().decode(ColorAdjust.self, from: old)
        #expect(try grade.lut == nil && !String(decoding: JSONEncoder().encode(grade), as: UTF8.self).contains("lut"))
        grade.lut = AppliedLUT(name: "Kodak", file: "assets/luts/a.cube", amount: 0.6)
        #expect(try JSONDecoder().decode(ColorAdjust.self, from: JSONEncoder().encode(grade)) == grade)
        // Without a strength it is at full strength; a wild one is brought into range.
        let bare = try JSONDecoder().decode(ColorAdjust.self, from: Data(#"{"lut":{"name":"a","file":"b","amount":7}}"#.utf8))
        #expect(bare.clamped.lut?.amount == 1 && bare.lut?.name == "a")
        #expect(GradeField.summary(grade).contains(#"lut "Kodak" 60%"#) && GradeField.description(grade).contains("LUT Kodak 60%"))
        try GradeField.apply("lut.amount-=0.2", to: &grade)
        #expect(abs((grade.lut?.amount ?? 0) - 0.4) < 1e-9)
        var none = ColorAdjust()
        #expect(throws: GradeField.Problem.self) { try GradeField.apply("lut.amount=1", to: &none) }
    }
}
