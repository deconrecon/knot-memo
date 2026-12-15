import Darwin
import Foundation

public enum KnotFileLockError: Error, LocalizedError, Equatable, Sendable {
    case openFailed(path: String, code: Int32)
    case lockFailed(path: String, code: Int32)

    public var errorDescription: String? {
        switch self {
        case .openFailed(let path, let code):
            let reason = NSError(domain: NSPOSIXErrorDomain, code: Int(code)).localizedDescription
            return "Failed to open lock file at \(path): \(reason) (errno \(code))"
        case .lockFailed(let path, let code):
            let reason = NSError(domain: NSPOSIXErrorDomain, code: Int(code)).localizedDescription
            return "Failed to acquire flock on \(path): \(reason) (errno \(code))"
        }
    }
}

/// Process- and thread-safe exclusive file lock backed by POSIX `flock` on `<root>/.knot/.lock`.
public final class KnotFileLock: @unchecked Sendable {
    public let rootDirectory: URL
    private let fileManager: FileManager

    public init(rootDirectory: URL, fileManager: FileManager = .default) {
        self.rootDirectory = rootDirectory
        self.fileManager = fileManager
    }

    public var lockFileURL: URL {
        rootDirectory
            .appendingPathComponent(".knot", isDirectory: true)
            .appendingPathComponent(".lock", isDirectory: false)
    }

    /// Acquires an exclusive advisory lock on `<root>/.knot/.lock`, runs `body`, and releases the lock.
    public func withLock<T>(_ body: () throws -> T) throws -> T {
        let metaDir = lockFileURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: metaDir, withIntermediateDirectories: true)

        let mode: mode_t = S_IRUSR | S_IWUSR | S_IRGRP | S_IROTH
        let fd = open(lockFileURL.path, O_CREAT | O_RDWR, mode)
        guard fd >= 0 else {
            throw KnotFileLockError.openFailed(path: lockFileURL.path, code: errno)
        }
        defer {
            _ = close(fd)
        }

        while true {
            if flock(fd, LOCK_EX) == 0 {
                break
            }
            if errno == EINTR {
                continue
            }
            throw KnotFileLockError.lockFailed(path: lockFileURL.path, code: errno)
        }
        defer {
            _ = flock(fd, LOCK_UN)
        }

        return try body()
    }
}
