import Foundation

/// File type from magic bytes. Extensions and Content-Type headers from remote servers are not trusted.
public enum MediaSniffer {
    public static func sniff(_ data: Data) -> (type: AssetMediaType, ext: String)? {
        let b = [UInt8](data.prefix(16))
        func has(_ bytes: [UInt8], at offset: Int = 0) -> Bool {
            b.count >= offset + bytes.count && Array(b[offset..<offset + bytes.count]) == bytes
        }
        if has([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return (.photo, "png") }
        if has([0xFF, 0xD8, 0xFF]) { return (.photo, "jpg") }
        if has(Array("GIF87a".utf8)) || has(Array("GIF89a".utf8)) { return (.photo, "gif") }
        if has(Array("RIFF".utf8)), has(Array("WEBP".utf8), at: 8) { return (.photo, "webp") }
        if has(Array("ftyp".utf8), at: 4), b.count >= 12 {
            switch String(decoding: b[8..<12], as: UTF8.self) {
            case "heic", "heix", "mif1": return (.photo, "heic")
            case "qt  ": return (.video, "mov")
            case "isom", "iso2", "iso4", "iso5", "iso6", "mp41", "mp42", "avc1", "M4V ", "dash": return (.video, "mp4")
            default: return nil
            }
        }
        return nil
    }
}
