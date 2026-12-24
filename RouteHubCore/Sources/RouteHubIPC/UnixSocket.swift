import Darwin
import Foundation

public enum UnixSocketError: LocalizedError, Equatable {
    case pathTooLong(path: String, limit: Int)
    case alreadyRunning
    case system(operation: String, code: Int32)

    public var errorDescription: String? {
        switch self {
        case .pathTooLong(let path, let limit):
            "The socket path is longer than macOS allows (\(path.utf8.count) of \(limit) bytes): \(path)"
        case .alreadyRunning:
            "Another copy of RouteHub is already running."
        case .system(let operation, let code):
            "\(operation) failed: \(String(cString: strerror(code)))"
        }
    }
}

public enum UnixSocket {
    /// `sun_path` holds 104 bytes on macOS, including the terminating NUL.
    public static let maximumPathLength = MemoryLayout.size(ofValue: sockaddr_un().sun_path) - 1

    /// Connects to a listening socket and returns its descriptor, which the caller closes.
    public static func connect(to url: URL) throws -> Int32 {
        try withAddress(of: url) { address, length in
            let descriptor = try makeSocket()
            while Darwin.connect(descriptor, address, length) != 0 {
                let code = errno
                if code == EINTR { continue }
                close(descriptor)
                throw UnixSocketError.system(operation: "connect", code: code)
            }
            return descriptor
        }
    }

    static func makeSocket() throws -> Int32 {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw UnixSocketError.system(operation: "socket", code: errno) }
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
        return descriptor
    }

    static func withAddress<T>(
        of url: URL, _ body: (UnsafePointer<sockaddr>, socklen_t) throws -> T
    ) throws -> T {
        let path = url.path(percentEncoded: false)
        guard path.utf8.count <= maximumPathLength else {
            throw UnixSocketError.pathTooLong(path: path, limit: maximumPathLength)
        }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: path.utf8)
        }
        return try withUnsafePointer(to: &address) { pointer in
            try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                try body($0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
    }
}

/// Accepts connections on a Unix socket that only this user can open.
///
/// A lock file, held for as long as the listener lives, decides which process owns the
/// socket. So a socket file left by a crash is safe to replace, and a second copy of the app
/// cannot take over the socket of the first.
public final class UnixSocketListener: Sendable {
    private let url: URL
    private let source: any DispatchSourceRead
    private let closed = DispatchSemaphore(value: 0)

    public init(
        socket url: URL, lock lockURL: URL, onConnection: @escaping @Sendable (Int32) -> Void
    ) throws {
        let lock = open(lockURL.path(percentEncoded: false), O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw UnixSocketError.system(operation: "open lock", code: errno) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            close(lock)
            throw UnixSocketError.alreadyRunning
        }
        let listening: Int32
        do {
            listening = try Self.listen(on: url)
        } catch {
            close(lock)
            throw error
        }
        self.url = url

        let source = DispatchSource.makeReadSource(
            fileDescriptor: listening, queue: DispatchQueue(label: "routehub.listener"))
        source.setEventHandler {
            let connection = accept(listening, nil, nil)
            guard connection >= 0 else { return }
            _ = fcntl(connection, F_SETFD, FD_CLOEXEC)
            onConnection(connection)
        }
        source.setCancelHandler { [closed] in
            close(listening)
            // Closing releases the lock, so it goes last.
            close(lock)
            closed.signal()
        }
        source.activate()
        self.source = source
    }

    /// Stops accepting connections, removes the socket file, and releases the lock before it
    /// returns.
    public func stop() {
        guard !source.isCancelled else { return }
        unlink(url.path(percentEncoded: false))
        source.cancel()
        closed.wait()
    }

    deinit { stop() }

    private static func listen(on url: URL) throws -> Int32 {
        try UnixSocket.withAddress(of: url) { address, length in
            let descriptor = try UnixSocket.makeSocket()
            let path = url.path(percentEncoded: false)
            unlink(path)
            guard bind(descriptor, address, length) == 0, chmod(path, 0o600) == 0,
                Darwin.listen(descriptor, 64) == 0
            else {
                let code = errno
                close(descriptor)
                throw UnixSocketError.system(operation: "listen", code: code)
            }
            return descriptor
        }
    }
}
