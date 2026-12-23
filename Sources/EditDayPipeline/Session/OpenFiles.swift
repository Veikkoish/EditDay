import Darwin
import Foundation

/// Whether a program of this user has a file open. Looks through the open files of every process itself: `proc_listpidspath` says
/// "no" now and then while the program that has the file opens and closes others, and a file in use would be deleted.
enum OpenFiles {
    static func contains(_ file: URL) -> Bool {
        var info = stat()
        guard stat(file.path, &info) == 0 else { return false }
        guard let pids = list(room: 512, { proc_listpids(UInt32(PROC_ALL_PIDS), 0, $0, $1) }, of: pid_t.self) else { return true }
        return pids.contains { $0 > 0 && has($0, info) }
    }

    /// Other users' processes cannot be looked at; they do not write into a project.
    private static func has(_ pid: pid_t, _ file: stat) -> Bool {
        guard let open = list(room: 256, { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0, $1) }, of: proc_fdinfo.self) else { return false }
        return open.contains { entry in
            guard entry.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) else { return false }
            var found = vnode_fdinfo()
            let size = Int32(MemoryLayout<vnode_fdinfo>.size)
            guard proc_pidfdinfo(pid, entry.proc_fd, PROC_PIDFDVNODEINFO, &found, size) == size else { return false }
            return found.pvi.vi_stat.vst_ino == file.st_ino && found.pvi.vi_stat.vst_dev == UInt32(bitPattern: file.st_dev)
        }
    }

    /// A list that filled its buffer may go on, so it is asked for again with more room.
    private static func list<T>(room: Int, _ ask: (UnsafeMutableRawPointer?, Int32) -> Int32, of type: T.Type) -> [T]? {
        var count = room
        while count < 1 << 22 {
            let size = count * MemoryLayout<T>.stride
            let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: MemoryLayout<T>.alignment)
            defer { buffer.deallocate() }
            let used = Int(ask(buffer, Int32(size)))
            guard used > 0 else { return nil }
            if used < size { return Array(UnsafeRawBufferPointer(start: buffer, count: used).bindMemory(to: T.self)) }
            count *= 4
        }
        return nil
    }
}
