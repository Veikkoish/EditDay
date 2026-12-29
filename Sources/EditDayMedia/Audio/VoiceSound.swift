import AVFoundation
import CryptoKit
import EditDayCore
import Foundation

/// The sounds to play instead of those in the files of the project, by source id and by audio track.
public struct VoiceFiles: Sendable, Equatable {
    public var sources: [String: URL] = [:]
    public var tracks: [UUID: URL] = [:]
    public init() {}
}

/// The enhanced voice of a file (`VoiceEnhancer`), as a file as long as the original in which every second is where it was. Made once
/// per file and amount and kept in the temporary folder: it can always be made again.
public enum VoiceSound {
    /// Raise when the sound changes.
    static let version = 4
    static let folder = FileManager.default.temporaryDirectory.appendingPathComponent("editday-voice", isDirectory: true)
    /// Together; a minute of stereo is 11 MB. What was used in the last hour stays whatever it takes.
    static let limit = 2_000_000_000
    /// Amounts of one file that are kept, and for how long a further one is safe from being taken away.
    static let kept = 3, safe = 900.0

    /// Where the enhanced sound of `file` is or will be; nil when the file cannot be read.
    public static func location(of file: URL, amount: Double) -> URL? {
        let real = file.resolvingSymlinksInPath()
        guard let values = try? FileManager.default.attributesOfItem(atPath: real.path), let size = values[.size] as? Int else { return nil }
        let changed = (values[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let name = SHA256.hash(data: Data("\(version)|\(real.path)|\(size)|\(changed)".utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent("\(name)-\(Int((amount * 100).rounded())).caf")
    }

    /// The enhanced sound, if it is there.
    public static func existing(of file: URL, amount: Double) -> URL? {
        guard let url = location(of: file, amount: amount), FileManager.default.fileExists(atPath: url.path) else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return url
    }

    /// Made now if it is missing; nil when the file has no sound.
    public static func make(of file: URL, amount: Double, progress: (@Sendable (Double) -> Void)? = nil) async throws(RenderError) -> URL? {
        if let made = existing(of: file, amount: amount) { return made }
        guard let url = location(of: file, amount: amount) else { throw .reader("Cannot read \(file.lastPathComponent)") }
        let sound: SoundReader
        do { sound = try await SoundReader.open(file) } catch {
            if case .noTracks = error { return nil }
            throw .reader("Cannot enhance the voice in \(file.lastPathComponent): \(error)")
        }
        try await BlockingIO.run { (flag) throws(RenderError) in
            let files = FileManager.default, draft = folder.appendingPathComponent(UUID().uuidString + ".caf")
            defer { try? files.removeItem(at: draft) }
            do {
                try files.createDirectory(at: folder, withIntermediateDirectories: true)
                RampSound.removeOld(in: folder, limit: limit)
                removeOtherAmounts(than: url)
                let bytes = sound.duration * SoundReader.rate * Double(2 * sound.channels)
                if let free = try folder.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity, Double(free) < bytes + 300_000_000 {
                    throw RenderError.reader("the disk is nearly full")
                }
                try write(sound, to: draft, amount: amount, flag: flag, progress: progress)
                do { try files.moveItem(at: draft, to: url) } catch { guard files.fileExists(atPath: url.path) else { throw error } }
            } catch {
                if flag.isCancelled { throw .cancelled }
                let reason = if case .reader(let text) = error as? RenderError { text } else { error.localizedDescription }
                throw .reader("Cannot enhance the voice in \(file.lastPathComponent): \(reason)")
            }
        }
        return url
    }

    /// Trying out amounts would otherwise leave a file for each.
    static func removeOtherAmounts(than url: URL) {
        guard let name = url.lastPathComponent.split(separator: "-").first else { return }
        let files = FileManager.default
        let others = ((try? files.contentsOfDirectory(at: url.deletingLastPathComponent(), includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .filter { $0.lastPathComponent.hasPrefix(name + "-") && $0.lastPathComponent != url.lastPathComponent }
            .map { (url: $0, age: -((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)?.timeIntervalSinceNow ?? 0)) }
            .sorted { $0.age < $1.age }
        for other in others.dropFirst(kept - 1) where other.age > safe { try? files.removeItem(at: other.url) }
    }

    // MARK: - Making it

    static func write(_ sound: SoundReader, to url: URL, amount: Double, flag: CancelFlag, progress: (@Sendable (Double) -> Void)?) throws {
        let total = Int((sound.duration * SoundReader.rate).rounded(.up)), channels = sound.channels
        let listener = try VoiceEnhancer.Listener(channels: channels, amount: amount)
        try blocks(of: sound, total: total, flag: flag, progress: { progress?($0 / 2) }) { listener.hear($0) }
        let gains = listener.gains(amount)
        var louder = 0.0
        for n in 0..<VoiceEnhancer.tries {
            let player = try VoiceEnhancer.Player(channels: channels, amount: amount, gains: gains, louder: louder), writer = try LimitedWriter(url, channels: channels)
            try blocks(of: sound, total: total, flag: flag, progress: { if n == 0 { progress?(0.5 + $0 / 2) } }) { try writer.add(player.play($0)) }
            guard let missing = VoiceEnhancer.shortfall(of: try writer.finish(), before: listener.loudness) else { break }
            louder += missing
        }
    }

    /// The whole file in blocks of a second, holes filled with silence, `total` frames in all.
    private static func blocks(of sound: SoundReader, total: Int, flag: CancelFlag, progress: (Double) -> Void, _ body: ([Float]) throws -> Void) throws {
        let channels = sound.channels, block = Int(SoundReader.rate)
        var held: [Float] = [], done = 0, failure: (any Error)?
        func give(all: Bool) {
            while failure == nil, done < total, held.count >= block * channels || (all && !held.isEmpty) {
                let count = min(block, held.count / channels, total - done)
                do { try body(Array(held.prefix(count * channels))) } catch { failure = error }
                held.removeFirst(count * channels)
                done += count
                progress(Double(done) / Double(total))
            }
        }
        try sound.stream(first: 0, frames: total, flag: flag) { part, at in
            // Times are rounded to a frame, so one that is off by a frame or two follows on.
            let missing = at - done - held.count / channels, early = missing < -2 ? min(-missing, part.count / channels) : 0
            if missing > 2 { held += [Float](repeating: 0, count: min(missing, total) * channels) }
            held += part.dropFirst(early * channels)
            give(all: false)
        }
        if let failure { throw failure }
        let short = total - done - held.count / channels
        if short > 0 { held += [Float](repeating: 0, count: short * channels) }
        give(all: true)
        if let failure { throw failure }
    }
}

/// Writes sound as 16-bit samples, its peaks held under the ceiling. Each second is limited together with half a second on either side,
/// far longer than the limiter remembers, so the seconds meet without a seam.
private final class LimitedWriter {
    private let file: AVAudioFile, format: AVAudioFormat, channels: Int, track: LoudnessTrack
    private let block = Int(SoundReader.rate), around = Int(SoundReader.rate) / 2
    /// Not written yet, after `behind` frames that are.
    private var held: [Float] = [], behind = 0

    init(_ url: URL, channels: Int) throws {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: SoundReader.rate, channels: AVAudioChannelCount(channels), interleaved: true)
        else { throw RenderError.reader("unknown sound format") }
        (self.format, self.channels) = (format, channels)
        track = try LoudnessTrack(channels: channels)
        file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: SoundReader.rate, AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
        ], commonFormat: .pcmFormatFloat32, interleaved: true)
    }

    func add(_ samples: [Float]) throws {
        held += samples
        while held.count / channels >= behind + block + around { try write(block) }
    }

    /// Gives the loudness of all of it.
    func finish() throws -> Double {
        while held.count / channels > behind { try write(min(block, held.count / channels - behind)) }
        return track.loudness
    }

    private func write(_ count: Int) throws {
        var part = Array(held.prefix((behind + count + around) * channels))
        Limiter.process(&part, sampleRate: SoundReader.rate, channels: channels, ceilingDBTP: VoiceEnhancer.ceilingDBTP)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)), let out = buffer.floatChannelData?[0] else {
            throw RenderError.reader("no memory for the sound")
        }
        part.withUnsafeBufferPointer { if let from = $0.baseAddress { out.update(from: from + behind * channels, count: count * channels) } }
        buffer.frameLength = AVAudioFrameCount(count)
        try file.write(from: buffer)
        track.add(Array(part[behind * channels..<(behind + count) * channels]))
        let past = max(0, behind + count - around)
        held.removeFirst(past * channels)
        behind += count - past
    }
}
