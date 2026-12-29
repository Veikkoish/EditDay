import Foundation

/// Reads `.cube` files (Adobe's Cube LUT format, with the input ranges Resolve writes). They come from anywhere, so nothing
/// in one is trusted: sizes are limited before anything is made of them, and every number is checked.
public enum CubeFile {
    public struct Problem: Error, Sendable, Equatable { public let message: String }

    /// A cube of 65 points with long numbers has about 10 MB.
    public static let maxBytes = 32 << 20
    public static let maxCube = 65
    public static let maxCurve = 65_536
    /// Values a little outside 0...1 are common; these are not colours.
    static let maxValue: Float = 1000

    /// `id` names the content, e.g. its hash.
    public static func parse(_ data: Data, id: String) throws(Problem) -> ColorLUT {
        guard data.count <= maxBytes else { throw Problem(message: "the file is larger than \(maxBytes >> 20) MB") }
        var reader = Reader()
        // The 0 at the end stops the number reader.
        let bytes = [UInt8](data) + [0]
        try bytes.withUnsafeBufferPointer { (all: UnsafeBufferPointer<UInt8>) throws(Problem) in try reader.read(all) }
        return try reader.lut(id: id)
    }

    private struct Reader {
        var size: Int?, isCurves = false
        var low = SIMD3<Float>.zero, high = SIMD3<Float>.one
        var values: [SIMD3<Float>] = []
        var expected = 0
        var line = 0

        mutating func read(_ all: UnsafeBufferPointer<UInt8>) throws(Problem) {
            let end = all.count - 1
            // The mark some editors put before UTF-8 text.
            var i = end >= 3 && all[0] == 0xEF && all[1] == 0xBB && all[2] == 0xBF ? 3 : 0
            while i < end {
                // LF, CR LF or CR alone, whatever the file was saved with. An empty line between CR and LF does no harm.
                var stop = i
                while stop < end, all[stop] != 10, all[stop] != 13 { stop += 1 }
                if stop == end || all[stop] == 10 || all[stop + 1] != 10 { line += 1 }
                while i < stop, isSpace(all[i]) { i += 1 }
                if i < stop, all[i] != UInt8(ascii: "#") {
                    if startsNumber(all[i]) { try row(all, i, stop) } else { try keyword(all, i, stop) }
                }
                i = stop + 1
            }
        }

        private mutating func row(_ all: UnsafeBufferPointer<UInt8>, _ start: Int, _ stop: Int) throws(Problem) {
            guard size != nil else { throw Problem(message: "colors come before the size of the table (line \(line))") }
            guard values.count < expected else { throw Problem(message: "it has more than the \(expected) colors its size says") }
            values.append(try three(all, start, stop))
        }

        private mutating func keyword(_ all: UnsafeBufferPointer<UInt8>, _ start: Int, _ stop: Int) throws(Problem) {
            var i = start
            while i < stop, !isSpace(all[i]) { i += 1 }
            let name = String(decoding: all[start..<min(i, start + 40)], as: UTF8.self)
            while i < stop, isSpace(all[i]) { i += 1 }
            switch name {
            case "LUT_1D_SIZE", "LUT_3D_SIZE":
                let curves = name == "LUT_1D_SIZE", limit = curves ? CubeFile.maxCurve : CubeFile.maxCube
                guard size == nil else {
                    throw Problem(message: curves == isCurves ? "it says its size twice" : "it has a 1D and a 3D table in one file, which EditDay does not read; export it as 3D only")
                }
                let given = try numbers(all, i, stop, count: 1)[0]
                guard given == given.rounded(), given >= 2 else { throw Problem(message: "the size on line \(line) is not a whole number of 2 or more") }
                guard given <= Float(limit) else { throw Problem(message: "it has more than \(limit) points\(curves ? "" : " a side"); export it with 33 or 65") }
                let n = Int(given)
                size = n; isCurves = curves; expected = curves ? n : n * n * n
                values.reserveCapacity(expected)
            case "DOMAIN_MIN": low = try three(all, i, stop)
            case "DOMAIN_MAX": high = try three(all, i, stop)
            case "LUT_1D_INPUT_RANGE", "LUT_3D_INPUT_RANGE":
                let range = try numbers(all, i, stop, count: 2)
                (low, high) = (SIMD3(repeating: range[0]), SIMD3(repeating: range[1]))
            case "LUT_IN_VIDEO_RANGE", "LUT_OUT_VIDEO_RANGE":
                throw Problem(message: "it is made for video levels (16–235); export it for full or data levels")
            default: break  // TITLE, and what other programs add
            }
        }

        private func three(_ all: UnsafeBufferPointer<UInt8>, _ start: Int, _ stop: Int) throws(Problem) -> SIMD3<Float> {
            let n = try numbers(all, start, stop, count: 3)
            return SIMD3(n[0], n[1], n[2])
        }

        /// Exactly `count` finite numbers, apart by spaces.
        private func numbers(_ all: UnsafeBufferPointer<UInt8>, _ start: Int, _ stop: Int, count: Int) throws(Problem) -> SIMD4<Float> {
            var out = SIMD4<Float>.zero, i = start, found = 0
            while i < stop {
                guard found < count, startsNumber(all[i]), let base = all.baseAddress else { throw wrong(count) }
                let text = UnsafeRawPointer(base + i).assumingMemoryBound(to: CChar.self)
                var end: UnsafeMutablePointer<CChar>?
                let value = Float(strtod(text, &end)), length = end.map { UnsafePointer($0) - text } ?? 0
                guard length > 0, i + length <= stop, i + length == stop || isSpace(all[i + length]), value.isFinite, abs(value) <= CubeFile.limit(count) else { throw wrong(count) }
                out[found] = value
                found += 1
                i += length
                while i < stop, isSpace(all[i]) { i += 1 }
            }
            guard found == count else { throw wrong(count) }
            return out
        }

        private func wrong(_ count: Int) -> Problem {
            Problem(message: "line \(line) should have \(count == 1 ? "a number" : "\(count) numbers")")
        }

        private func isSpace(_ c: UInt8) -> Bool { c == 32 || c == 9 }
        private func startsNumber(_ c: UInt8) -> Bool { (48...57).contains(c) || c == 45 || c == 43 || c == 46 }

        func lut(id: String) throws(Problem) -> ColorLUT {
            guard let size else { throw Problem(message: "it is not a .cube file: nothing in it says LUT_3D_SIZE or LUT_1D_SIZE") }
            guard values.count == expected else { throw Problem(message: "it is cut off: \(values.count) of \(expected) colors are there") }
            guard all(high .> low) else { throw Problem(message: "its input range ends before it begins") }
            return ColorLUT(id: id, size: size, isCurves: isCurves, low: low, high: high, values: values)
        }
    }

    /// A size may be larger than a colour.
    private static func limit(_ count: Int) -> Float { count == 1 ? Float(Int32.max) : maxValue }
}
