import EditDayMedia
import Foundation
import Observation

/// What the recorder needs from a capture device; `AudioRecorder` is the real one.
public protocol AudioCapturing: Sendable {
    func start(deviceID: String?, file: URL) async throws
    func stop() async throws -> URL
}

extension AudioRecorder: AudioCapturing {}

/// Records a voice take in real time: 3, 2, 1 countdown, then capture from the chosen input until stopped.
/// The finished take is handed to `save` with its start time, and lands on its own audio track.
@MainActor @Observable
public final class VoiceRecording {
    public enum Phase: Equatable, Sendable { case idle, countdown(Int), recording, saving }

    public private(set) var phase: Phase = .idle
    public private(set) var elapsed: Double = 0
    public private(set) var errorMessage: String?
    public private(set) var devices: [AudioInputDevice] = []
    /// nil: the system default input.
    public var selectedDeviceID: String?

    public static let countdownFrom = 3
    @ObservationIgnored private let capture: any AudioCapturing
    @ObservationIgnored private let listDevices: @Sendable () -> [AudioInputDevice]
    @ObservationIgnored private let step: Duration
    @ObservationIgnored private let scratch: URL
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var clock: Task<Void, Never>?
    @ObservationIgnored private var startTime = 0.0
    @ObservationIgnored private var save: (@MainActor (URL, Double) async -> Void)?

    public init(capture: any AudioCapturing = AudioRecorder(),
                devices: @escaping @Sendable () -> [AudioInputDevice] = AudioInputDevices.available,
                step: Duration = .seconds(1),
                scratch: URL = FileManager.default.temporaryDirectory) {
        self.capture = capture; self.listDevices = devices; self.step = step; self.scratch = scratch
    }

    public var isBusy: Bool { phase != .idle }

    /// Rescans inputs; a selection that disappeared falls back to the default.
    public func refreshDevices() {
        devices = listDevices()
        if let id = selectedDeviceID, !devices.contains(where: { $0.id == id }) { selectedDeviceID = nil }
    }

    /// Counts down, then records. `go` runs the moment capture is live and returns the project time the take starts at
    /// (the app starts playback there). `save` stores the finished file at that time.
    public func begin(go: @escaping @MainActor () -> Double,
                      save: @escaping @MainActor (_ file: URL, _ startTime: Double) async -> Void) {
        guard phase == .idle else { return }
        errorMessage = nil
        self.save = save
        let device = selectedDeviceID
        let file = scratch.appending(path: "editday-take-" + UUID().uuidString + ".m4a")
        task = Task {
            for n in stride(from: Self.countdownFrom, through: 1, by: -1) {
                phase = .countdown(n)
                try? await Task.sleep(for: step)
                if Task.isCancelled { phase = .idle; return }
            }
            do {
                try await capture.start(deviceID: device, file: file)
            } catch {
                errorMessage = (error as? AudioRecorderError)?.message ?? error.localizedDescription
                phase = .idle; return
            }
            startTime = go()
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

    /// Cancels a countdown, or ends a take and saves it.
    public func stop() {
        switch phase {
        case .countdown:
            task?.cancel()
        case .recording:
            phase = .saving
            clock?.cancel()
            let save = save
            task = Task {
                do {
                    let file = try await capture.stop()
                    await save?(file, startTime)
                    try? FileManager.default.removeItem(at: file)
                } catch {
                    errorMessage = (error as? AudioRecorderError)?.message ?? error.localizedDescription
                }
                phase = .idle
            }
        case .idle, .saving: break
        }
    }
}
