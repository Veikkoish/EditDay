import EditDayCore
import EditDayMedia
import Foundation
import Observation

/// Records a voice take in real time: 3, 2, 1 countdown, then capture from the chosen input.
/// A take can be paused; Resume continues from its end, Replace records from the playhead over what was there.
/// Stop (or Done while paused) joins the segments into one file and hands it to `save` with its start time. A take that
/// cannot be saved is kept, paused, until Done works or the user discards it.
@MainActor @Observable
public final class VoiceRecording {
    public enum Phase: Equatable, Sendable { case idle, countdown(Int), recording, paused, saving }

    public private(set) var phase: Phase = .idle
    /// Seconds into the segment being recorded.
    public private(set) var elapsed: Double = 0
    public private(set) var errorMessage: String?
    public private(set) var devices: [AudioInputDevice] = []
    /// The take so far (segments already captured).
    public private(set) var take = VoiceTake()
    /// The take could not be added to the project; it is still here.
    public private(set) var saveFailed = false
    /// Leave out what the Mac's speakers play during the take.
    public var withoutSpeakers = true
    /// How loud each file of the take was, `LinkedWaveform.rate` a second.
    private var peaks: [URL: [UInt8]] = [:]
    /// nil: the system default input.
    public var selectedDeviceID: String?

    public static let countdownFrom = 3
    public typealias Stitch = @Sendable (_ pieces: [AudioStitchPiece], _ output: URL) async throws -> Void
    @ObservationIgnored private let capture: any AudioCapturing
    @ObservationIgnored private let listDevices: @Sendable () -> [AudioInputDevice]
    @ObservationIgnored private let measure: @Sendable (URL) async -> Double?
    @ObservationIgnored private let stitch: Stitch
    @ObservationIgnored private let step: Duration
    @ObservationIgnored private let scratch: URL
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var clock: Task<Void, Never>?
    @ObservationIgnored private var segmentStart = 0.0
    @ObservationIgnored private var segmentFile: URL?
    /// Nothing of the latest segment could be read back.
    @ObservationIgnored private var lost = false
    @ObservationIgnored private var go: (@MainActor (Double?) -> Double)?
    @ObservationIgnored private var halt: (@MainActor () -> Void)?
    @ObservationIgnored private var save: (@MainActor (URL, Double) async -> Bool)?

    public init(capture: any AudioCapturing = VoiceCapture(),
                devices: @escaping @Sendable () -> [AudioInputDevice] = AudioInputDevices.available,
                measure: @escaping @Sendable (URL) async -> Double? = { try? await MediaProbe.probe($0).duration },
                stitch: @escaping Stitch = { try await AudioStitcher.stitch($0, to: $1) },
                step: Duration = .seconds(1),
                scratch: URL = FileManager.default.temporaryDirectory) {
        self.capture = capture; self.listDevices = devices; self.measure = measure; self.stitch = stitch
        self.step = step; self.scratch = scratch
    }

    public var isBusy: Bool { phase != .idle }
    /// Something was recorded that is not in the project yet.
    public var hasUnsavedTake: Bool { phase == .recording || phase == .saving || !take.isEmpty }
    /// Length of the take from its start to its end, in seconds.
    public var takeLength: Double { (take.end ?? 0) - (take.start ?? 0) }

    /// What was recorded so far on the timeline, growing while it records.
    public var waveform: [(span: WaveformSpan, peaks: [UInt8])] {
        var pieces = take
        if phase == .recording || phase == .saving, let segmentFile, !lost, !pieces.files.contains(segmentFile) { pieces.add(file: segmentFile, start: segmentStart, duration: elapsed) }
        return pieces.pieces.map { (WaveformSpan(range: $0.start..<$0.end, audioAt: $0.sourceStart), peaks[$0.file] ?? []) }
    }

    /// Fills the waveform up to `time` in the segment with the loudness since the last call.
    private func hear(_ level: Double, until time: Double) {
        guard let segmentFile else { return }
        let have = peaks[segmentFile]?.count ?? 0, wanted = Int(time * Double(LinkedWaveform.rate))
        guard wanted > have else { return }
        peaks[segmentFile, default: []].append(contentsOf: repeatElement(UInt8(clamping: Int(level * 255)), count: wanted - have))
    }

    /// Rescans inputs; a selection that disappeared falls back to the default.
    public func refreshDevices() {
        devices = listDevices()
        if let id = selectedDeviceID, !devices.contains(where: { $0.id == id }) { selectedDeviceID = nil }
    }

    /// Starts a new take. `go(from)` runs the moment capture is live: it starts playback at `from`
    /// (nil: the playhead) and returns the project time the segment starts at. `halt` stops playback on pause/stop.
    /// `save` stores the finished take at its start time and says whether that worked.
    public func begin(go: @escaping @MainActor (_ from: Double?) -> Double,
                      halt: @escaping @MainActor () -> Void = {},
                      save: @escaping @MainActor (_ file: URL, _ startTime: Double) async -> Bool) {
        guard phase == .idle else { return }
        saveFailed = false
        take = VoiceTake()
        self.go = go; self.halt = halt; self.save = save
        record(from: nil)
    }

    /// Continues a paused take from its end.
    public func resume() {
        guard phase == .paused, let end = take.end else { return }
        record(from: end)
    }

    /// Continues a paused take from the playhead, replacing what was recorded there.
    public func replace() {
        guard phase == .paused else { return }
        record(from: nil)
    }

    /// Ends the segment being recorded and waits.
    public func pause() {
        guard phase == .recording else { return }
        endSegment { [weak self] in self?.phase = .paused }
    }

    /// Cancels a countdown, or ends the take and saves it.
    public func stop() {
        switch phase {
        case .countdown:
            task?.cancel()
        case .recording:
            endSegment { [weak self] in await self?.finish() }
        case .paused:
            errorMessage = nil
            phase = .saving
            task = Task { await finish() }
        case .idle, .saving: break
        }
    }

    /// Throws a paused take away.
    public func discard() {
        guard phase == .paused else { return }
        errorMessage = nil
        clear()
    }

    private func record(from: Double?) {
        errorMessage = nil
        saveFailed = false
        let device = selectedDeviceID, withoutSpeakers = withoutSpeakers
        let file = scratch.appending(path: "editday-take-" + UUID().uuidString + ".m4a")
        let fallback: Phase = take.isEmpty ? .idle : .paused
        task = Task {
            for n in stride(from: Self.countdownFrom, through: 1, by: -1) {
                phase = .countdown(n)
                try? await Task.sleep(for: step)
                if Task.isCancelled { phase = fallback; return }
            }
            do {
                try await capture.start(deviceID: device, file: file, withoutSpeakers: withoutSpeakers)
            } catch {
                report(error); phase = fallback; return
            }
            segmentFile = file
            segmentStart = go?(from) ?? from ?? 0
            elapsed = 0
            _ = capture.level()
            phase = .recording
            clock = Task {
                let began = ContinuousClock.now
                while !Task.isCancelled {
                    let d = ContinuousClock.now - began
                    elapsed = Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
                    hear(capture.level(), until: elapsed)
                    if capture.endedByItself {
                        endSegment { [weak self] in self?.pauseAfterInterruption() }
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(50))
                }
            }
        }
    }

    /// Stops capture, adds the segment to the take, then runs `then`.
    private func endSegment(then: @escaping @MainActor () async -> Void) {
        phase = .saving
        clock?.cancel()
        halt?()
        let start = segmentStart, recorded = elapsed, file = segmentFile
        lost = false
        task = Task {
            do {
                let file = try await capture.stop()
                let duration = await measure(file) ?? recorded
                take.add(file: file, start: start, duration: duration > 0 ? duration : recorded)
            } catch {
                report(error)
                // What was written before the failure is often fine.
                if let file, let duration = await measure(file), duration > 0 {
                    take.add(file: file, start: start, duration: duration)
                } else {
                    lost = true
                }
            }
            await then()
        }
    }

    private func pauseAfterInterruption() {
        guard !take.isEmpty else { phase = .idle; return }
        errorMessage = "Recording stopped by itself; the microphone may have been disconnected. "
            + (lost ? "The last part was lost; what you recorded before it is kept." : "The take up to there is kept.")
        phase = .paused
    }

    private func finish() async {
        guard let start = take.start else { clear(); return }
        var saved = false
        do {
            if let whole = take.singleWholeFile {
                saved = await save?(whole, start) ?? false
            } else {
                let joined = scratch.appending(path: "editday-voiceover-" + UUID().uuidString + ".m4a")
                defer { try? FileManager.default.removeItem(at: joined) }
                try await stitch(take.pieces, joined)
                saved = await save?(joined, start) ?? false
            }
        } catch {
            report(error)
        }
        if saved { clear(); return }
        saveFailed = true
        errorMessage = (errorMessage.map { $0 + " " } ?? "") + "The voice-over was not added. The take is kept: press Done to try again."
        phase = .paused
    }

    private func clear() {
        for file in take.files { try? FileManager.default.removeItem(at: file) }
        take = VoiceTake()
        peaks = [:]
        saveFailed = false
        phase = .idle
    }

    private func report(_ error: Error) {
        errorMessage = (error as? AudioRecorderError)?.message ?? error.localizedDescription
    }
}
