import Foundation

public struct WipeProgress: Sendable {
    public var written: Int64 = 0
    public var remaining: Int64 = 0
    public var isFlushing = false
    public init() {}
}

/// Overwrites free space by filling it with random data, then releasing it.
///
/// The fill files are unlinked the moment they are opened. They have no name, so
/// nothing can be left behind: the system frees the space even if the app crashes
/// or the Mac loses power.
///
/// This can't promise that data is unrecoverable. APFS holds back a little space
/// that no app can fill, and SSDs keep spare blocks that no software can address.
/// On APFS test images, a wipe removed about 99% of a deleted file or more.
public final class FreeSpaceWiper: @unchecked Sendable {
    public enum Outcome: Sendable { case finished, cancelled }

    private let directory: String
    private let reserve: Int64
    private let finalReserve: Int64
    private let lock = NSLock()
    private var cancelled = false
    private var current = WipeProgress()

    /// - Parameters:
    ///   - directory: a writable folder on the disk to wipe.
    ///   - reserve: free space to keep while filling, so that macOS and open apps keep
    ///     working.
    ///   - finalReserve: free space to keep during the brief last step, which overwrites
    ///     most of the reserve too.
    public init(directory: String, reserve: Int64, finalReserve: Int64) {
        self.directory = directory
        self.reserve = reserve
        self.finalReserve = min(reserve, finalReserve)
    }

    /// 2% of the disk, at most 2 GB.
    public static func standardReserve(total: Int64) -> Int64 { min(2_000_000_000, total / 50) }

    public var progress: WipeProgress { lock.withLock { current } }
    public func cancel() { lock.withLock { cancelled = true } }

    public func run() async throws -> Outcome {
        try await withCheckedThrowingContinuation { continuation in
            Thread.detachNewThread { [self] in
                continuation.resume(with: Result { try fill() })
            }
        }
    }

    private func fill() throws -> Outcome {
        var files: [Int32] = [try openFile()]
        defer { files.forEach { close($0) } }
        let chunk = 8 << 20
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: chunk, alignment: 16384)
        defer { buffer.deallocate() }

        // APFS lowers its free space figure only once data is committed, so count
        // uncommitted writes here and commit often. Otherwise the reserve is overrun.
        let commitInterval: Int64 = 256 << 20
        var committedFree = try freeSpace()
        var uncommitted: Int64 = 0
        var fileIsEmpty = true
        // APFS always leaves the same area for last, so extra passes never reach the
        // reserve. Instead, the last step dips into most of it for a moment.
        var keepFree = reserve
        // Shrinks near the end, when only small gaps are left.
        var largestWrite = chunk

        while true {
            if uncommitted >= commitInterval {
                try commit(files.last!)
                (committedFree, uncommitted) = (try freeSpace(), 0)
            }
            let free = min(committedFree - uncommitted, try freeSpace()) - keepFree
            lock.withLock { current.remaining = max(0, free) }
            if lock.withLock({ cancelled }) { return .cancelled }
            let length = Int(min(Int64(largestWrite), free)) & ~4095
            if length <= 0 {
                guard keepFree > finalReserve else { break }
                try commit(files.last!)
                (committedFree, uncommitted) = (try freeSpace(), 0)
                // The commit may reveal more space to fill before the final dip.
                if committedFree - reserve < Int64(chunk) {
                    keepFree = finalReserve
                    lock.withLock { current.isFlushing = true }
                }
                continue
            }

            arc4random_buf(buffer, length)
            let count = write(files.last!, buffer, length)
            if count > 0 {
                fileIsEmpty = false
                uncommitted += Int64(count)
                lock.withLock { current.written += Int64(count) }
            } else if errno == EINTR {
                continue
            } else if errno == ENOSPC {
                // Full, or just no room for a write this large.
                if uncommitted > 0 {
                    try? commit(files.last!)
                    (committedFree, uncommitted) = (try freeSpace(), 0)
                } else if largestWrite > 4096 {
                    largestWrite /= 2
                } else {
                    break
                }
            } else if errno == EFBIG, !fileIsEmpty {  // FAT disks limit files to 4 GB
                try commit(files.last!)
                files.append(try openFile())
                fileIsEmpty = true
            } else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
        // Make sure the data reached the drive before the space is released.
        lock.withLock { current.isFlushing = true }
        do { try commit(files.last!) } catch let error as POSIXError where error.code == .ENOSPC {}
        return .finished
    }

    private func commit(_ file: Int32) throws {
        if fcntl(file, F_FULLFSYNC) != 0 && fsync(file) != 0 {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private func openFile() throws -> Int32 {
        let path = directory + "/.disklens-wipe-" + UUID().uuidString
        let file = open(path, O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard unlink(path) == 0 else {
            let code = errno
            close(file)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        _ = fcntl(file, F_NOCACHE, 1)
        return file
    }

    private func freeSpace() throws -> Int64 {
        var info = statfs()
        guard statfs(directory, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return Int64(info.f_bavail) * Int64(info.f_bsize)
    }
}
