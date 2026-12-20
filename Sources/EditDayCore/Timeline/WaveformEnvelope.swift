/// Reduces source peaks to a normalized set of display bars.
public enum WaveformEnvelope {
    public static func bars(_ values: [Float], count: Int) -> [Float] {
        guard !values.isEmpty, count > 0 else { return [] }
        let size = min(count, values.count)
        var result = [Float](repeating: 0, count: size)
        for index in 0..<size {
            let lower = index * values.count / size
            let upper = (index + 1) * values.count / size
            result[index] = values[lower..<upper].max() ?? 0
        }
        let peak = result.max() ?? 0
        return peak > 0 ? result.map { $0 / peak } : result
    }
}
