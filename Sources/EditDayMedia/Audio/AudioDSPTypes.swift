import Foundation

/// Loudness of a signal per ITU-R BS.1770-4 / EBU R128.
///
/// All values are finite so the struct always encodes to JSON:
/// - `integratedLUFS` is floored at −70 (the absolute gate) for silence or signals shorter than one 400 ms block.
/// - `truePeakDBTP` and `samplePeakDBFS` are floored at −144 dB (digital silence).
public struct Loudness: Codable, Sendable, Equatable {
    public var integratedLUFS: Double
    public var truePeakDBTP: Double
    public var samplePeakDBFS: Double

    public init(integratedLUFS: Double, truePeakDBTP: Double, samplePeakDBFS: Double) {
        self.integratedLUFS = integratedLUFS
        self.truePeakDBTP = truePeakDBTP
        self.samplePeakDBFS = samplePeakDBFS
    }
}

public enum AudioDSPError: Error, Equatable, Sendable {
    case unreadable(path: String, message: String)
    case noAudioTrack(path: String)
    case unsupportedFormat(path: String, message: String)
}

enum DSP {
    /// Floor for peak levels in dB (digital silence).
    static let peakFloorDB = -144.0
    /// Floor for integrated loudness (absolute gate).
    static let loudnessFloorLUFS = -70.0

    static func amplitudeToDB(_ a: Double) -> Double {
        a > 0 ? max(peakFloorDB, 20 * log10(a)) : peakFloorDB
    }

    static func dbToAmplitude(_ db: Double) -> Double { pow(10, db / 20) }
}
