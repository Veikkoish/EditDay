import Darwin
import Foundation

/// Watches one path (file or directory) with a `DispatchSource` vnode source and calls `handler` on any change.
///
/// Atomic saves replace the file (`rename(2)` over it), so the watched inode is deleted/renamed: the watcher then
/// re-opens the path and re-arms on the new inode (calling `handler` again). A missing path is retried every
/// `retryInterval` until it appears (e.g. `derived/activity.jsonl` before the first write).
///
/// `@unchecked Sendable`: all mutable state (`source`, `cancelled`) is only touched on the private serial `queue`.
final class FileWatcher: @unchecked Sendable {
    let url: URL
    private let queue: DispatchQueue
    private let handler: @Sendable () -> Void
    private let retryInterval: TimeInterval
    private var source: (any DispatchSourceFileSystemObject)?
    private var cancelled = false

    init(url: URL, retryInterval: TimeInterval = 0.1, handler: @escaping @Sendable () -> Void) {
        self.url = url
        self.retryInterval = retryInterval
        self.handler = handler
        queue = DispatchQueue(label: "editday.session.watch.\(url.lastPathComponent)")
    }

    /// Watching has begun when this returns: every later change calls `handler`.
    func start() {
        queue.sync { self.arm(notify: false) }
    }

    func cancel() {
        queue.sync {
            cancelled = true
            source?.cancel()
            source = nil
        }
    }

    deinit {
        source?.cancel()
    }

    /// Must run on `queue`.
    private func arm(notify: Bool) {
        guard !cancelled, source == nil else { return }
        let fd = open(url.path, O_EVTONLY | O_CLOEXEC)
        guard fd >= 0 else {
            queue.asyncAfter(deadline: .now() + retryInterval) { [weak self] in self?.arm(notify: true) }
            return
        }
        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .extend, .delete, .rename, .attrib, .link, .revoke], queue: queue)
        src.setEventHandler { [weak self, weak src] in
            guard let self, let src else { return }
            let events = src.data
            self.handler()
            if !events.isDisjoint(with: [.delete, .rename, .revoke]) {
                src.cancel()
                self.source = nil
                self.arm(notify: true)
            }
        }
        src.setCancelHandler { close(fd) }
        source = src
        src.resume()
        if notify { handler() }
    }
}
