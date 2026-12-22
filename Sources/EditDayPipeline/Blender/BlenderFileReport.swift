import EditDayCore
import Foundation

/// What is in a `.blend`: enough to choose a scene, a subject and a shot. Written by `inspect.py`.
public struct BlenderFileReport: Codable, Sendable, Equatable {
    public struct Part: Codable, Sendable, Equatable {
        public var name: String
        /// Longest side, metres.
        public var size: Double
        public var polygons: Int
    }

    public struct Scene: Codable, Sendable, Equatable {
        public var name: String
        public var active: Bool
        public var camera: String?
        public var cameras: [String]
        public var lights: Int
        public var fps: Double
        public var frameStart: Int
        public var frameEnd: Int
        public var frameCurrent: Int
        public var engine: String
        public var animated: [String]
        public var size: [Double]
        public var polygons: Int
        public var floors: [String]
        public var parts: [Part]
        public var partCount: Int
        public var collections: [String]
        public var materials: [String]

        var lines: [String] {
            let cm = size.map { Format.number(($0 * 1000).rounded() / 10) }.joined(separator: " × ")
            var out = ["scene \"\(name)\"\(active ? " (active)" : ""): \(partCount) parts, \(polygons / 1000)k polygons, \(cm) cm"]
            guard partCount > 0 else { return out }
            out.append("  cameras: \(cameras.isEmpty ? "none" : cameras.map { $0 == camera ? "\($0) (active)" : $0 }.joined(separator: ", ")); lights: \(lights)")
            if !animated.isEmpty { out.append("  animated: \(animated.prefix(6).joined(separator: ", ")); frames \(frameStart)–\(frameEnd) at \(Format.number(fps)) fps") }
            if !floors.isEmpty { out.append("  floor: \(floors.joined(separator: ", "))") }
            if !collections.isEmpty { out.append("  collections: \(collections.prefix(10).joined(separator: ", "))") }
            out.append("  largest parts: \(parts.prefix(10).map(\.name).joined(separator: ", "))")
            if !materials.isEmpty { out.append("  materials: \(materials.prefix(10).joined(separator: ", "))") }
            return out
        }
    }

    public var scenes: [Scene]
    /// Absolute paths of linked `.blend` files and images.
    public var libraries: [String]
    public var images: [String]
    public var notes: [String]
    public var version: String

    public var humanLines: [String] { scenes.flatMap(\.lines) + notes.map { "note: \($0)" } }
}
