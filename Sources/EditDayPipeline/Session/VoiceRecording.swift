import EditDayCore
import EditDayMedia
import Foundation
import Observation

/// What the recorder needs from a capture device; `AudioRecorder` is the real one.
public protocol AudioCapturing: Sendable {
    func start(deviceID: String?, file: URL) async throws
    func stop() async throws -> URL
}

extension AudioRecorder: AudioCapturing {}

/// Records a voice take in real time: 3, 2, 1 countdown, then capture from the chosen input.
/// A take can be paused; Resume continues from its end, Replace records from the playhead over what was there.
/// Stop (or Done while paused) joins the segments into one file and hands it to `save` with its start time.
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
    @ObservationIgnored private var go: (@MainActor (Double?) -> Double)?
    @ObservationIgnored private var halt: (@MainActor () -> Void)?
    @ObservationIgnored private var save: (@MainActor (URL, Double) async -> Void)?

    public init(capture: any AudioCapturing = AudioRecorder(),
                devices: @escaping @Sendable () -> [AudioInputDevice] = AudioInputDevices.available,
                measure: @escaping @Sendable (URL) async -> Double? = { try? await MediaProbe.probe($0).duration },
                stitch: @escaping Stitch = { try await AudioStitcher.stitch($0, to: $1) },
                step: Duration = .seconds(1),
                scratch: URL = FileManager.default.temporaryDirectory) {
        self.capture = capture; self.listDevices = devices; self.measure = measure; self.stitch = stitch
        self.step = step; self.scratch = scratch
    }

    public var isBusy: Bool { phase != .idle }
    /// Length of the take from its start to its end, in seconds.
    public var takeLength: Double { (take.end ?? 0) - (take.start ?? 0) }

    /// Rescans inputs; a selection that disappeared falls back to the default.
    public func refreshDevices() {
        devices = listDevices()
        if let id = selectedDeviceID, !devices.contains(where: { $0.id == id }) { selectedDeviceID = nil }
    }

    /// Starts a new take. `go(from)` runs the moment capture is live: it starts playback at `from`
    /// (nil: the playhead) and returns the project time the segment starts at. `halt` stops playback on pause/stop.
    /// `save` stores the finished take at its start time.
    public func begin(go: @escaping @MainActor (_ from: Double?) -> Double,
                      halt: @escaping @MainActor () -> Void = {},
                      save: @escaping @MainActor (_ file: URL, _ startTime: Double) async -> Void) {
        guard phase == .idle else { return }
        errorMessage = nil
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
            phase = .saving
            task = Task { await finish() }
        case .idle, .saving: break
        }
    }

    private func record(from: Double?) {
        errorMessage = nil
        let device = selectedDeviceID
        let file = scratch.appending(path: "editday-take-" + UUID().uuidString + ".m4a")
        let fallback: Phase = take.isEmpty ? .idle : .paused
        task = Task {
            for n in stride(from: Self.countdownFrom, through: 1, by: -1) {
                phase = .countdown(n)
                try? await Task.sleep(for: step)
                if Task.isCancelled { phase = fallback; return }
            }
            do {
                try await capture.start(deviceID: device, file: file)
            } catch {
                report(error); phase = fallback; return
            }
            segmentStart = go?(from) ?? from ?? 0
            elapsed = 0
            phase = .recording
            clock = Task {
                let began = ContinuousClock.now
                while !Task.isCancelled {
                    let d = ContinuousClock.now - began
                    elapsed = Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
        }
    }

    /// Stops capture, adds the segment to the take, then runs `then`.
    private func endSegment(then: @escaping @MainActor () async -> Void) {
        phase = .saving
        clock?.cancel()
        halt?()
        let start = segmentStart, recorded = elapsed
        task = Task {
            do {
                let file = try await capture.stop()
                let duration = await measure(file) ?? recorded
                take.add(file: file, start: start, duration: duration > 0 ? duration : recorded)
            } catch {
                report(error)
            }
            await then()
        }
    }

    private func finish() async {
        defer {
            for file in take.files { try? FileManager.default.removeItem(at: file) }
            take = VoiceTake()
            phase = .idle
        }
        guard let start = take.start else { return }
        do {
            if let whole = take.singleWholeFile {
                await save?(whole, start)
            } else {
                let joined = scratch.appending(path: "editday-voiceover-" + UUID().uuidString + ".m4a")
                defer { try? FileManager.default.removeItem(at: joined) }
                try await stitch(take.pieces, joined)
                await save?(joined, start)
            }
        } catch {
            report(error)
        }
    }

    private func report(_ error: Error) {
        errorMessage = (error as? AudioRecorderError)?.message ?? error.localizedDescription
    }
}
