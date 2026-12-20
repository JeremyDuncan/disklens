import CryptoKit
import Foundation

public struct DuplicateFile: Identifiable, Sendable {
    public let item: CleanupItem
    let stamp: FileStamp
    /// Files with the same nonzero clone ID share storage, so deleting one frees nothing.
    let cloneID: UInt64
    public var id: String { item.path }
}

public struct DuplicateGroup: Identifiable, Sendable {
    public let id: String
    /// Oldest first.
    public let files: [DuplicateFile]

    public init(id: String, files: [DuplicateFile]) { (self.id, self.files) = (id, files) }

    /// Space that comes back when these copies go, allowing for shared storage.
    public func freed(byRemoving paths: Set<String>) -> Int64 {
        var seen = Set(files.filter { !paths.contains($0.id) && $0.cloneID != 0 }.map(\.cloneID))
        return files.filter { paths.contains($0.id) }.reduce(0) { total, file in
            if file.cloneID != 0, !seen.insert(file.cloneID).inserted { return total }
            return total + file.item.size
        }
    }

    public var recoverable: Int64 { freed(byRemoving: Set(files.dropFirst().map(\.id))) }
}

/// Identifies a file's exact state, to notice changes made after it was compared.
struct FileStamp: Equatable, Sendable {
    let device: Int32, inode: UInt64, length: Int64, seconds: Int, nanoseconds: Int

    init?(path: String) {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_flags & UInt32(SF_DATALESS) == 0 else { return nil }
        (device, inode, length) = (info.st_dev, info.st_ino, info.st_size)
        (seconds, nanoseconds) = (info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec)
    }
}

public enum DuplicateFinder {
    /// Finds files with identical contents. Same size first, then a sample from each
    /// end, then a SHA-256 of everything, so most files are never read in full.
    public static func find(in tree: FileTree, minSize: Int64 = 1_000_000,
                            progress: @Sendable @escaping (Double) -> Void = { _ in }) async -> [DuplicateGroup] {
        var bySize: [Int64: [DuplicateFile]] = [:]
        var seen = Set<[UInt64]>()
        for id in tree.personalFiles(minSize: minSize) {
            let path = tree.path(of: id)
            guard let stamp = FileStamp(path: path), TrashPolicy.refusal(for: path) == nil,
                  seen.insert([UInt64(bitPattern: Int64(stamp.device)), stamp.inode]).inserted else { continue }
            let item = CleanupItem(path: path, size: tree.entry(id).size, fileCount: 1,
                                   lastChanged: Date(timeIntervalSince1970: TimeInterval(stamp.seconds)))
            bySize[stamp.length, default: []].append(DuplicateFile(item: item, stamp: stamp, cloneID: cloneID(path)))
        }
        let sampled = await split(bySize.values.filter { $0.count > 1 }, by: { digest($0, sampleOnly: true) }, progress: { _ in })
        let groups = await split(sampled.map(\.files), by: { digest($0, sampleOnly: false) }, progress: progress)
        return groups.map { key, files in
            DuplicateGroup(id: key, files: files.sorted { ($0.item.lastChanged, $0.id) < ($1.item.lastChanged, $1.id) })
        }
        .sorted { $0.recoverable > $1.recoverable }
    }

    /// The last check before deleting. Keeps a file when it changed since the comparison,
    /// or when the copy that was meant to stay is gone or different.
    /// - Parameter allowingLast: accept groups where every copy was selected on purpose.
    public static func safeToRemove(_ paths: Set<String>, from groups: [DuplicateGroup], allowingLast: Bool = false) -> Set<String> {
        var safe = Set<String>()
        for group in groups {
            let unchanged = group.files.filter { FileStamp(path: $0.id) == $0.stamp }
            let wantsAllGone = allowingLast && group.files.allSatisfy { paths.contains($0.id) }
            guard wantsAllGone || unchanged.contains(where: { !paths.contains($0.id) }) else { continue }
            safe.formUnion(unchanged.map(\.id).filter(paths.contains))
        }
        return safe
    }

    private static func split(_ groups: [[DuplicateFile]], by key: @Sendable @escaping (DuplicateFile) -> String?,
                              progress: @Sendable (Double) -> Void) async -> [(key: String, files: [DuplicateFile])] {
        let work = groups.enumerated().flatMap { index, files in files.map { (index, $0) } }
        let totalBytes = max(1, work.reduce(Int64(0)) { $0 + $1.1.item.size })
        var result: [String: [DuplicateFile]] = [:]
        var doneBytes: Int64 = 0
        await withTaskGroup(of: (String?, DuplicateFile).self) { tasks in
            var next = work.makeIterator()
            func add() {
                guard !Task.isCancelled, let (index, file) = next.next() else { return }
                tasks.addTask { (key(file).map { "\(index)-\($0)" }, file) }
            }
            for _ in 0..<4 { add() }
            for await (key, file) in tasks {
                if let key { result[key, default: []].append(file) }
                doneBytes += file.item.size
                progress(Double(doneBytes) / Double(totalBytes))
                add()
            }
        }
        return Task.isCancelled ? [] : result.filter { $0.value.count > 1 }.map { ($0.key, $0.value) }
    }

    private static func digest(_ file: DuplicateFile, sampleOnly: Bool) -> String? {
        let fd = open(file.id, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        _ = fcntl(fd, F_NOCACHE, 1)
        let capacity = sampleOnly ? 64 << 10 : 4 << 20
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 16384)
        defer { buffer.deallocate() }
        var hash = SHA256()
        var offsets: [off_t] = sampleOnly ? [0, max(0, file.stamp.length - Int64(capacity))] : [0]
        while !offsets.isEmpty {
            if Task.isCancelled { return nil }
            let offset = offsets.removeFirst()
            let count = pread(fd, buffer, capacity, offset)
            if count < 0 { return nil }
            hash.update(bufferPointer: UnsafeRawBufferPointer(start: buffer, count: count))
            if !sampleOnly, count > 0 { offsets.append(offset + off_t(count)) }
        }
        // Reject files that changed while they were being read.
        guard FileStamp(path: file.id) == file.stamp else { return nil }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func cloneID(_ path: String) -> UInt64 {
        var request = attrlist()
        request.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        request.forkattr = attrgroup_t(bitPattern: ATTR_CMNEXT_CLONEID)
        var reply = [UInt8](repeating: 0, count: 32)
        guard getattrlist(path, &request, &reply, reply.count, UInt32(FSOPT_ATTR_CMN_EXTENDED | FSOPT_NOFOLLOW)) == 0 else { return 0 }
        return reply.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: UInt32.self) >= 12 ? $0.loadUnaligned(fromByteOffset: 4, as: UInt64.self) : 0 }
    }
}
