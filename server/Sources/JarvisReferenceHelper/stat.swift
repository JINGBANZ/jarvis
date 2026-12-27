#if !canImport(Darwin)
import CStatx
import Foundation

/// Darwin's `stat`, as far as it is used here. Linux keeps the birth time out of its own, and without
/// it a new file that reuses a deleted one's inode would pass for that file renamed.
struct stat {
    var st_dev: UInt64 = 0
    var st_ino: UInt64 = 0
    var st_mode: mode_t = 0
    var st_size: Int = 0
    var st_blocks: Int64 = 0
    var st_birthtimespec = timespec()
    var st_mtimespec = timespec()
    var st_ctimespec = timespec()
}

func lstat(_ path: String, _ info: inout stat) -> Int32 { read(AT_FDCWD, path, AT_SYMLINK_NOFOLLOW, &info) }

func fstat(_ descriptor: Int32, _ info: inout stat) -> Int32 {
    let emptyPath: Int32 = 0x1000 // AT_EMPTY_PATH, which Glibc hides like statx.
    return read(descriptor, "", emptyPath, &info)
}

private func read(_ directory: Int32, _ path: String, _ flags: Int32, _ info: inout stat) -> Int32 {
    func time(_ value: statx_timestamp) -> timespec { timespec(tv_sec: Int(value.tv_sec), tv_nsec: Int(value.tv_nsec)) }
    var status = statx()
    guard statx(directory, path, flags, STATX_BASIC_STATS | STATX_BTIME, &status) == 0 else { return -1 }
    info = stat(st_dev: UInt64(status.stx_dev_major) << 32 | UInt64(status.stx_dev_minor), st_ino: status.stx_ino,
                st_mode: mode_t(status.stx_mode), st_size: Int(status.stx_size), st_blocks: Int64(status.stx_blocks),
                st_birthtimespec: time(status.stx_btime), st_mtimespec: time(status.stx_mtime),
                st_ctimespec: time(status.stx_ctime))
    return 0
}
#endif
