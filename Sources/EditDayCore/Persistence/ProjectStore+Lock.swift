import Foundation

extension ProjectStore {
    /// The project's `.lock`, held by a caller that writes derived files which must not interleave with other
    /// writers (e.g. `words.json` + its manual-text marker). Not reentrant: never take it inside `mutate`/`save`.
    public struct HeldLock: Sendable {
        let lock: FileLock

        /// Unlocks. Call exactly once.
        public func release() { lock.release() }
    }

    /// Takes the project lock (waits up to `lockTimeout`, then `.locked`). Blocks: call off the cooperative pool.
    public func acquireExclusive() throws(StoreError) -> HeldLock {
        HeldLock(lock: try acquireLock())
    }
}
