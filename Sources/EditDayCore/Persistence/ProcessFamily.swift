import Darwin

/// Programs started by a program, and by those.
public enum ProcessFamily {
    public static func descendants(of id: pid_t) -> [pid_t] {
        var found: [pid_t] = [], next = [id]
        while let parent = next.popLast(), found.count < 500 {
            var children = [pid_t](repeating: 0, count: 256)
            let count = proc_listchildpids(parent, &children, Int32(children.count * MemoryLayout<pid_t>.size))
            guard count > 0 else { continue }
            let some = children.filter { $0 > 0 && !found.contains($0) }
            found += some; next += some
        }
        return found
    }
}
