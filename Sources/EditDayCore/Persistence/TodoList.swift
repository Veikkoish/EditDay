import Foundation

/// What EditDay itself should learn: one list for all projects, `todo.md` in EditDay's home, which a coding agent can work
/// through. Plain Markdown checkboxes, free to edit by hand.
public struct TodoList: Sendable {
    public let file: URL
    public init(paths: EditDayPaths) { file = paths.todoFile }

    /// The lines still to do, without their boxes.
    public func open() throws(StoreError) -> [String] {
        try lines().compactMap { Self.item($0) }
    }

    /// Adds a line at the end. False when the same thing is on the list already.
    @discardableResult
    public func add(_ text: String, date: Date = Date()) throws(StoreError) -> Bool {
        let text = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !text.isEmpty else { throw .io(path: file.path, message: "nothing to add") }
        let existing = try lines()
        let known = existing.compactMap { Self.item($0) }.map { Self.words($0) }
        guard !known.contains(where: { $0.caseInsensitiveCompare(text) == .orderedSame }) else { return false }
        let day = date.formatted(.iso8601.year().month().day())
        var addition = "- [ ] \(day) \(text)\n"
        if !FileIO.exists(file) {
            addition = "# EditDay to do\n\nThings EditDay cannot do yet, added with `eday todo add`. Tick or delete lines freely.\n\n" + addition
        } else if existing.last?.isEmpty == false {
            addition = "\n" + addition
        }
        try FileIO.createDirectory(file.deletingLastPathComponent())
        // Appended in one write, so two agents adding at once lose nothing.
        let handle = Darwin.open(file.path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
        guard handle >= 0 else { throw .io(path: file.path, message: String(cString: strerror(errno))) }
        defer { close(handle) }
        let data = Array(addition.utf8)
        guard write(handle, data, data.count) == data.count else { throw .io(path: file.path, message: String(cString: strerror(errno))) }
        return true
    }

    private func lines() throws(StoreError) -> [String] {
        guard FileIO.exists(file) else { return [] }
        return String(decoding: try FileIO.read(file), as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    private static func item(_ line: String) -> String? {
        let line = line.trimmingCharacters(in: .whitespaces)
        guard line.hasPrefix("- [ ] ") else { return nil }
        return String(line.dropFirst(6))
    }

    /// An item without its date.
    private static func words(_ item: String) -> String {
        let parts = item.split(separator: " ", maxSplits: 1)
        guard parts.count == 2, parts[0].count == 10, parts[0].allSatisfy({ $0.isNumber || $0 == "-" }) else { return item }
        return String(parts[1])
    }
}
