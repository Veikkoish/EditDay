import CoreVideo
import Foundation

/// The colour label inside an HEVC stream (in its SPS), which is separate from the one in the file.
///
/// The hardware decoder labels frames as the file says. When it is taken (there is room for a few dozen decoders on the whole Mac), macOS decodes
/// in software, and those frames carry the stream's own label: it then converts every frame but the first to the
/// composition's colours, unseen, and `Rec709Converter` would convert them again. So both labels have to say the same. (H.264 frames get the file's label either way.)
enum BitstreamColor {
    /// Code points of ITU-T H.273, as the stream stores them.
    struct Code: Equatable {
        var primaries: UInt8, transfer: UInt8, matrix: UInt8
    }

    static func code(_ color: RecordedColor) -> Code {
        func byte(_ value: Int32) -> UInt8 { UInt8(clamping: value) }
        return Code(primaries: byte(CVColorPrimariesGetIntegerCodePointForString(color.primaries as CFString)),
                    transfer: byte(CVTransferFunctionGetIntegerCodePointForString(color.transfer as CFString)),
                    matrix: byte(CVYCbCrMatrixGetIntegerCodePointForString(color.matrix as CFString)))
    }

    /// `atom` (an `hvcC`) with primaries and transfer 709 in every SPS that says `code`. The matrix stays. Nil when it has no such SPS or
    /// cannot be read; the frames are then labelled as before.
    static func labelled709(hvcC atom: Data, code: Code) -> Data? {
        let bytes = [UInt8](atom)
        var out: [UInt8] = [], at = 0, changed = false
        func take(_ count: Int) -> [UInt8]? {
            guard at + count <= bytes.count else { return nil }
            defer { at += count }
            return Array(bytes[at..<(at + count)])
        }
        func number(_ pair: some Collection<UInt8>) -> Int { pair.reduce(0) { $0 << 8 | Int($1) } }
        guard let start = take(23) else { return nil }
        out += start
        for _ in 0..<start[22] {
            guard let head = take(3) else { return nil }
            out += head
            for _ in 0..<number(head[1...]) {
                guard let size = take(2), var unit = take(number(size)) else { return nil }
                if head[0] & 0x3F == 33, let new = relabelled(unit, code: code), new.count <= 0xFFFF {
                    unit = new
                    changed = true
                }
                out += [UInt8(unit.count >> 8), UInt8(unit.count & 0xFF)] + unit
            }
        }
        return changed ? Data(out + bytes[at...]) : nil
    }

    /// The label is found by its value: "is described" (1 bit), then the three code points. 25 bits do not occur twice by chance; if they
    /// do, nothing is touched.
    private static func relabelled(_ unit: [UInt8], code: Code) -> [UInt8]? {
        let header = 2
        guard unit.count > header + 4 else { return nil }
        var bits = unescaped(unit[header...]).flatMap { byte in (0..<8).map { byte >> (7 - $0) & 1 } }
        func pattern(_ values: [UInt8]) -> [UInt8] { [1] + values.flatMap { v in (0..<8).map { v >> (7 - $0) & 1 } } }
        let wanted = pattern([code.primaries, code.transfer, code.matrix])
        guard bits.count > wanted.count else { return nil }
        let places = (0...(bits.count - wanted.count)).filter { bits[$0..<($0 + wanted.count)].elementsEqual(wanted) }
        guard places.count == 1, let place = places.first else { return nil }
        bits.replaceSubrange(place..<(place + wanted.count), with: pattern([1, 1, code.matrix]))
        let bytes = stride(from: 0, to: bits.count, by: 8).map { i in bits[i..<(i + 8)].reduce(UInt8(0)) { $0 << 1 | $1 } }
        return unit[..<header] + escaped(bytes)
    }

    /// Without the 3s that keep "0 0 0…3" out of a stream.
    static func unescaped(_ bytes: ArraySlice<UInt8>) -> [UInt8] {
        var out: [UInt8] = [], zeros = 0
        for byte in bytes {
            if zeros >= 2, byte == 3 { zeros = 0; continue }
            zeros = byte == 0 ? zeros + 1 : 0
            out.append(byte)
        }
        return out
    }

    static func escaped(_ bytes: [UInt8]) -> [UInt8] {
        var out: [UInt8] = [], zeros = 0
        for byte in bytes {
            if zeros >= 2, byte <= 3 { out.append(3); zeros = 0 }
            zeros = byte == 0 ? zeros + 1 : 0
            out.append(byte)
        }
        return out
    }
}
