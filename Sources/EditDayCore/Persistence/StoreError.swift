import Foundation

/// Errors from `ProjectStore`, `Config` and `ActiveProject`. eday maps them to exit codes.
public enum StoreError: Error, Equatable, Sendable {
    case notFound(path: String)
    case alreadyExists(path: String)
    case decode(path: String, message: String)
    case unsupportedSchemaVersion(Int)
    /// On-disk version differs from the caller's expected version.
    case conflict(expected: Int, found: Int)
    /// Same version on disk, different bytes (edited without a version bump).
    case modifiedExternally(path: String)
    /// Another process holds `.lock`.
    case locked(holderPID: Int32?)
    /// A save that relies on the caller holding `.lock` was made without it; nothing was written.
    case lockNotHeld(path: String)
    case io(path: String, message: String)
    /// The `mutate` body threw a non-`StoreError`; nothing was written.
    case mutationFailed(command: String, message: String)
}
