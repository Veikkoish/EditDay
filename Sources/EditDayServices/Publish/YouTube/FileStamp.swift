import Darwin
import Foundation

/// Inode, size and mtime of an open file, to detect a render that changes under an upload.
public struct FileStamp: Sendable, Equatable {
    public var inode: UInt64
    public var size: Int64
    public var seconds: Int
    public var nanoseconds: Int

    init(_ info: stat) {
        inode = UInt64(info.st_ino)
        size = Int64(info.st_size)
        seconds = info.st_mtimespec.tv_sec
        nanoseconds = info.st_mtimespec.tv_nsec
    }

    public init(handle: FileHandle) throws(YouTubeError) {
        var info = stat()
        guard fstat(handle.fileDescriptor, &info) == 0 else { throw .io("cannot read the render file") }
        self.init(info)
    }

    public var mtime: Double { Double(seconds) + Double(nanoseconds) / 1_000_000_000 }

    /// Throws unless both the open file and whatever is at `path` now are still this file, unmodified.
    public func verify(handle: FileHandle, path: String) throws(YouTubeError) {
        var info = stat()
        guard try FileStamp(handle: handle) == self, stat(path, &info) == 0, FileStamp(info) == self else {
            throw .io("the render file changed during the upload; the upload was stopped. Publish again.")
        }
    }
}
