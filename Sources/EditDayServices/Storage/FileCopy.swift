import Darwin
import Foundation

/// Copies one file with its metadata: an instant clone on the same APFS disk, else byte by byte with progress.
enum FileCopy {
    private final class Report {
        let size: Double
        let progress: (Double) -> Void
        init(size: Double, progress: @escaping (Double) -> Void) { self.size = size; self.progress = progress }
    }

    /// `destination` must not exist. A failed copy leaves nothing behind.
    static func copy(_ source: URL, to destination: URL, progress: ((Double) -> Void)?) throws {
        guard let progress else { return try FileManager.default.copyItem(at: source, to: destination) }
        let size = ((try? FileManager.default.attributesOfItem(atPath: source.path))?[.size] as? NSNumber)?.doubleValue ?? 0
        let report = Report(size: max(1, size), progress: progress)
        let state = copyfile_state_alloc()
        defer { copyfile_state_free(state) }
        let callback: copyfile_callback_t = { what, stage, state, _, _, context in
            guard what == COPYFILE_COPY_DATA, stage == COPYFILE_PROGRESS, let context else { return COPYFILE_CONTINUE }
            var copied: off_t = 0
            copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied)
            let report = Unmanaged<Report>.fromOpaque(context).takeUnretainedValue()
            report.progress(min(1, Double(copied) / report.size))
            return COPYFILE_CONTINUE
        }
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(callback, to: UnsafeRawPointer.self))
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), Unmanaged.passUnretained(report).toOpaque())
        let result = withExtendedLifetime(report) {
            copyfile(source.path, destination.path, state, copyfile_flags_t(COPYFILE_ALL | COPYFILE_CLONE))
        }
        guard result == 0 else {
            let code = errno
            if code != EEXIST { try? FileManager.default.removeItem(at: destination) }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }
}
