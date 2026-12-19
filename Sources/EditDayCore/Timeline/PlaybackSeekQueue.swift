import Foundation

/// Coalesces seeks while one is in flight. Callers start each returned request and report completion by ID.
public struct PlaybackSeekQueue: Sendable, Equatable {
    public struct Request: Sendable, Equatable {
        public var id: Int
        public var time: Double
        public var precise: Bool

        public init(id: Int, time: Double, precise: Bool) {
            self.id = id; self.time = time; self.precise = precise
        }
    }

    private var nextID = 0
    private var current: Request?
    private var pending: Request?

    public init() {}

    public var isSeeking: Bool { current != nil }

    /// Returns a request to start immediately, or replaces the pending request.
    public mutating func submit(time: Double, precise: Bool) -> Request? {
        guard time.isFinite, time >= 0 else { return nil }
        nextID &+= 1
        let request = Request(id: nextID, time: time, precise: precise)
        guard current == nil else {
            pending = request
            return nil
        }
        current = request
        return request
    }

    /// A completion from an invalidated or superseded request cannot change the queue.
    public mutating func complete(id: Int) -> Request? {
        guard current?.id == id else { return nil }
        current = pending
        pending = nil
        return current
    }

    /// Invalidates outstanding callbacks while preserving the ID sequence.
    public mutating func reset() {
        current = nil
        pending = nil
    }
}
