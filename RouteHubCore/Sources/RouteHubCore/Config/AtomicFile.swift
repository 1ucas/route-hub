import Darwin
import Foundation

enum AtomicFile {
    /// Writes to a temporary file in the same folder, then renames it over `url`. A reader sees
    /// the old content or the new one, never a part of it.
    static func write(_ data: Data, to url: URL, permissions: mode_t) throws {
        let temporary = url.deletingLastPathComponent()
            .appending(path: ".\(url.lastPathComponent).routehub-\(UUID().uuidString)")
        let path = temporary.path(percentEncoded: false)
        // Created with its final permissions, so the content is never readable by others.
        let descriptor = open(path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, permissions)
        guard descriptor >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        do {
            // The umask may have removed bits the original file had.
            guard fchmod(descriptor, permissions) == 0 else {
                throw POSIXError(.init(rawValue: errno) ?? .EIO)
            }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
            try handle.write(contentsOf: data)
            try handle.synchronize()
            close(descriptor)
            guard rename(path, url.path(percentEncoded: false)) == 0 else {
                throw POSIXError(.init(rawValue: errno) ?? .EIO)
            }
        } catch {
            unlink(path)
            throw error
        }
    }
}
