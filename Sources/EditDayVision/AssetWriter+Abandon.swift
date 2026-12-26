import AVFoundation

extension AVAssetWriter {
    private struct Unfinished: @unchecked Sendable { let writer: AVAssetWriter }

    /// Gives up the file at once. `cancelWriting` waits for the system's encoder, which under load has been seen to never answer, so
    /// it is left to do that by itself: whoever cancelled must not wait with it. Nothing may be appended afterwards.
    func abandon() {
        if status == .writing {
            let open = Unfinished(writer: self)
            DispatchQueue.global(qos: .utility).async { open.writer.cancelWriting() }
        }
        try? FileManager.default.removeItem(at: outputURL)
    }
}
