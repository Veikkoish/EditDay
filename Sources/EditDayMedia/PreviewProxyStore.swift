import AVFoundation
import EditDayCore
import Foundation

public enum PreviewProxyError: Error, Sendable {
    case invalidSource
    case unavailable
    case incompatible(String)
    case io(String)
}

/// Disposable preview files. Callers must never substitute these into export inputs.
public struct PreviewProxyStore: Sendable {
    public let directory: URL
    public init(directory: URL) { self.directory = directory }

    private struct Stamp: Codable, Equatable {
        var path: String
        var mediaID: String
        var size: Int64
        var modified: Date
    }

    private struct Manifest: Codable {
        var source: Stamp
        var movie: UUID
        var bytes: Int64
        var modified: Date
    }

    private func manifestPath(_ source: Source) -> URL? {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        guard !source.id.isEmpty, source.id.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
        return directory.appendingPathComponent(source.id + ".json")
    }

    private func moviePath(_ id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString + ".mov")
    }

    private func fileInfo(_ url: URL) -> (bytes: Int64, modified: Date)? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber, let date = attrs[.modificationDate] as? Date else { return nil }
        return (size.int64Value, date)
    }

    private func stamp(_ source: Source, url: URL) -> Stamp? {
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: resolved.path),
              let size = attrs[.size] as? NSNumber, let date = attrs[.modificationDate] as? Date else { return nil }
        return Stamp(path: resolved.path, mediaID: source.mediaId, size: size.int64Value, modified: date)
    }

    /// Returns only a completed proxy for the current source generation.
    public func existing(_ source: Source, original: URL) -> URL? {
        guard let path = manifestPath(source), let current = stamp(source, url: original),
              let data = try? Data(contentsOf: path),
              let saved = try? JSONDecoder().decode(Manifest.self, from: data), saved.source == current,
              let info = fileInfo(moviePath(saved.movie)), info.bytes == saved.bytes,
              info.modified == saved.modified else { return nil }
        return moviePath(saved.movie)
    }

    public func generate(_ source: Source, original: URL, progress: (@Sendable (Double) -> Void)? = nil) async throws -> URL {
        guard let manifest = manifestPath(source), let before = stamp(source, url: original) else {
            throw PreviewProxyError.invalidSource
        }
        if let existing = existing(source, original: original) { return existing }
        let files = FileManager.default
        let id = UUID()
        let temporary = directory.appendingPathComponent(id.uuidString + ".partial.mov")
        let movie = moviePath(id)
        defer { try? files.removeItem(at: temporary) }
        do {
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
            let asset = AVURLAsset(url: original)
            guard let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPreset960x540) else {
                throw PreviewProxyError.unavailable
            }
            let watcher = progress.map { report in
                Task { [states = exporter.states(updateInterval: 0.2)] in
                    for await case .exporting(let done) in states { report(done.fractionCompleted) }
                }
            }
            defer { watcher?.cancel() }
            try await exporter.export(to: temporary, as: .mov)
            try Task.checkCancellation()
            let a = try await MediaProbe.probe(original)
            let b = try await MediaProbe.probe(temporary)
            guard let x = a.displaySize, let y = b.displaySize, x.width > 0, x.height > 0,
                  y.width > 0, y.height > 0, y.width <= x.width, y.height <= x.height,
                  abs(Double(y.width) / Double(y.height) / (Double(x.width) / Double(x.height)) - 1) < 0.02,
                  abs(a.duration - b.duration) <= max(0.05, 1 / max(a.fps ?? 30, 1)),
                  a.hasAudio == b.hasAudio, stamp(source, url: original) == before else {
                throw PreviewProxyError.incompatible("Video dimensions, duration, audio, or source changed.")
            }
            try await compatibleTracks(asset, AVURLAsset(url: temporary), tolerance: max(0.05, 1 / max(a.fps ?? 30, 1)))
            try Task.checkCancellation()
            guard stamp(source, url: original) == before else { throw PreviewProxyError.incompatible("Source changed.") }
            // Movies are immutable. Concurrent generations publish their own movie through one atomic manifest.
            try files.moveItem(at: temporary, to: movie)
            do {
                guard let info = fileInfo(movie) else { throw PreviewProxyError.incompatible("Output is missing.") }
                let record = Manifest(source: before, movie: id, bytes: info.bytes, modified: info.modified)
                try JSONEncoder().encode(record).write(to: manifest, options: .atomic)
            } catch {
                try? files.removeItem(at: movie)
                throw error
            }
            return movie
        } catch let error as PreviewProxyError {
            throw error
        } catch {
            throw PreviewProxyError.io(error.localizedDescription)
        }
    }

    private func compatibleTracks(_ original: AVURLAsset, _ proxy: AVURLAsset, tolerance: Double) async throws {
        for type in [AVMediaType.video, .audio] {
            let a = try await original.loadTracks(withMediaType: type)
            let b = try await proxy.loadTracks(withMediaType: type)
            guard a.count == b.count else { throw PreviewProxyError.incompatible("Track count changed for \(type).") }
            for (left, right) in zip(a, b) {
                let x = try await left.load(.timeRange), y = try await right.load(.timeRange)
                guard abs(x.start.seconds - y.start.seconds) <= tolerance,
                      abs(x.duration.seconds - y.duration.seconds) <= tolerance else {
                    throw PreviewProxyError.incompatible("Track timing changed for \(type): \(x) vs \(y).")
                }
                if type == .video {
                    let p = try await left.load(.preferredTransform), q = try await right.load(.preferredTransform)
                    func basis(_ t: CGAffineTransform) -> [Double] {
                        let u = max(hypot(t.a, t.b), 1e-9), v = max(hypot(t.c, t.d), 1e-9)
                        return [t.a / u, t.b / u, t.c / v, t.d / v]
                    }
                    if !zip(basis(p), basis(q)).allSatisfy({ abs($0 - $1) < 0.01 }) {
                        // Export may bake the track transform into pixels. Compare upright frames before accepting it.
                        guard try await uprightFramesMatch(original, proxy, range: x) else {
                            throw PreviewProxyError.incompatible("Video orientation changed.")
                        }
                    }
                }
            }
        }
    }

    private func uprightFramesMatch(_ original: AVURLAsset, _ proxy: AVURLAsset, range: CMTimeRange) async throws -> Bool {
        let a = AVAssetImageGenerator(asset: original), b = AVAssetImageGenerator(asset: proxy)
        for generator in [a, b] {
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 96, height: 96)
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
        }
        func pixels(_ image: CGImage) -> [UInt8]? {
            let side = 64
            guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                          bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                  let data = context.data else { return nil }
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: side * side * 4))
        }
        for fraction in [0.1, 0.5, 0.9] {
            let time = CMTimeAdd(range.start, CMTimeMultiplyByFloat64(range.duration, multiplier: fraction))
            let (left, _) = try await a.image(at: time)
            let (right, _) = try await b.image(at: time)
            guard let x = pixels(left), let y = pixels(right) else { return false }
            let difference = zip(x, y).reduce(0.0) { $0 + abs(Double($1.0) - Double($1.1)) } / Double(x.count)
            guard difference < 20 else { return false }
        }
        return true
    }
}
