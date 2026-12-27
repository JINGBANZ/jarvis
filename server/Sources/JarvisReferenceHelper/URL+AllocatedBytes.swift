import Foundation

extension URL {
    /// The disk space a regular file takes up; zero for anything else.
    func allocatedBytes() throws -> Int64 {
        #if canImport(Darwin)
        let values = try resourceValues(forKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey])
        return values.isRegularFile == true ? Int64(values.totalFileAllocatedSize ?? 0) : 0
        #else
        // Foundation counts Linux's 512-byte blocks as if each were a whole 4 KB one.
        var info = stat()
        guard lstat(path, &info) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        return info.st_mode & S_IFMT == S_IFREG ? info.st_blocks * 512 : 0
        #endif
    }
}
