import Foundation

public struct ScanProgress: Sendable {
    public var files = 0
    public var folders = 0
    public var bytes: Int64 = 0
    public var unreadable = 0
    public var currentPath = ""
    public init() {}
}

/// Walks a folder with several threads using `getattrlistbulk`, which returns
/// names and sizes for many files per system call. It only reads metadata.
///
/// - Stays on one volume: mount points are skipped, which also stops the Data
///   volume being counted twice (once via `/Users`, once via `/System/Volumes`).
/// - Counts space actually allocated on disk, and hard-linked files once.
/// - Never downloads cloud-only files or folders.
public final class DiskScanner: @unchecked Sendable {
    public let tree: FileTree

    private struct Job {
        let path: [UInt8]  // no trailing NUL
        let node: NodeID
        let fallback: FileCategory
    }
    private struct FileKey: Hashable { let device: Int32, inode: UInt64 }

    private let condition = NSCondition()
    private var jobs: [Job] = []
    private var activeWorkers = 0
    private var cancelled = false
    private var progressValue = ScanProgress()
    private let linkLock = NSLock()
    private var seenLinks = Set<FileKey>()

    public init(path: String) {
        var resolved = path
        if let real = realpath(path, nil) {
            resolved = String(cString: real)
            free(real)
        }
        // For whole volumes the file count is known, which avoids regrowing the arrays.
        var expected = 0
        var info = statfs()
        let probe = resolved == "/" ? "/System/Volumes/Data" : resolved
        if statfs(probe, &info) == 0, resolved == "/" || DiskScanner.mountPoint(of: info) == resolved {
            expected = min(Int(info.f_files &- info.f_ffree), 40_000_000)
            expected = max(0, expected) + expected / 8
        }
        tree = FileTree(rootPath: resolved, expectedCount: expected)
    }

    private static func mountPoint(of info: statfs) -> String {
        var info = info
        return withUnsafePointer(to: &info.f_mntonname) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
    }

    public var progress: ScanProgress {
        condition.lock()
        defer { condition.unlock() }
        return progressValue
    }

    public func cancel() {
        condition.lock()
        cancelled = true
        condition.broadcast()
        condition.unlock()
    }

    /// Runs to completion. Returns false if the scan was cancelled.
    public func run(threads: Int = max(4, min(ProcessInfo.processInfo.activeProcessorCount, 12))) async -> Bool {
        jobs = [Job(path: Array(tree.rootPath.utf8), node: FileTree.root, fallback: .other)]
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let group = DispatchGroup()
            for index in 0..<threads {
                group.enter()
                let thread = Thread { [self] in
                    work()
                    group.leave()
                }
                thread.name = "DiskLens scan \(index)"
                thread.qualityOfService = .userInitiated
                thread.start()
            }
            group.notify(queue: .global()) { done.resume() }
        }
        return condition.withLock { !cancelled }
    }

    private func work() {
        // Cloud-only folders must not be fetched just to be measured.
        _ = setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD,
                           IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        let reader = DirectoryReader()
        while true {
            condition.lock()
            while jobs.isEmpty && activeWorkers > 0 && !cancelled { condition.wait() }
            guard !cancelled, let job = jobs.popLast() else {
                condition.broadcast()
                condition.unlock()
                return
            }
            activeWorkers += 1
            condition.unlock()

            let (found, delta) = process(job, with: reader)

            condition.lock()
            jobs.append(contentsOf: found)
            activeWorkers -= 1
            progressValue.files += delta.files
            progressValue.folders += 1
            progressValue.bytes += delta.bytes
            progressValue.unreadable += delta.unreadable
            if progressValue.folders % 64 == 0 {
                progressValue.currentPath = String(decoding: job.path, as: UTF8.self)
            }
            if found.count > 1 || (jobs.isEmpty && activeWorkers == 0) {
                condition.broadcast()
            }
            condition.unlock()
        }
    }

    private func process(_ job: Job, with reader: DirectoryReader) -> ([Job], ScanProgress) {
        var delta = ScanProgress()
        var children: [Node] = []
        var names: [UInt8] = []
        var subfolders: [(index: Int, path: [UInt8], fallback: FileCategory)] = []
        let prefix = job.path == [0x2F] ? [] : job.path

        let status = reader.read(path: job.path) { item in
            var node = Node()
            node.nameOffset = UInt32(names.count)
            node.nameLength = UInt16(item.name.count)
            node.modified = UInt32(clamping: item.modified)
            names.append(contentsOf: item.name)
            if item.isDirectory {
                node.flags = Node.directory
                if !item.isMountPoint && !item.isCloudOnly {
                    subfolders.append((children.count, prefix + [0x2F] + item.name,
                                       Classifier.fallback(directory: item.name, inherited: job.fallback)))
                }
            } else {
                node.fileCount = 1
                node.size = item.size
                if item.linkCount > 1, !isFirstLink(device: item.device, inode: item.inode) { node.size = 0 }
                node.category = Classifier.byExtension[PackedExtension(fileName: item.name)] ?? job.fallback
                delta.files += 1
                delta.bytes += node.size
            }
            children.append(node)
        }

        if status != 0 && status != ENOENT {
            delta.unreadable = 1
            tree.markUnreadable(job.node)
        }
        guard !children.isEmpty else { return ([], delta) }
        let base = tree.append(children: children, names: names, to: job.node)
        return (subfolders.map { Job(path: $0.path, node: base + NodeID($0.index), fallback: $0.fallback) }, delta)
    }

    private func isFirstLink(device: Int32, inode: UInt64) -> Bool {
        linkLock.lock()
        defer { linkLock.unlock() }
        return seenLinks.insert(FileKey(device: device, inode: inode)).inserted
    }
}

/// Reads one directory at a time into a reusable buffer. One instance per thread.
private final class DirectoryReader {
    struct Item {
        var name: UnsafeBufferPointer<UInt8>
        var device: Int32 = 0
        var isDirectory = false
        var modified: Int = 0
        var isCloudOnly = false
        var inode: UInt64 = 0
        var isMountPoint = false
        var linkCount: UInt32 = 1
        var size: Int64 = 0
    }

    private let capacity = 256 * 1024
    private let buffer: UnsafeMutableRawPointer

    init() { buffer = .allocate(byteCount: 256 * 1024, alignment: 16) }
    deinit { buffer.deallocate() }

    /// Returns 0 or the errno that stopped the read.
    func read(path: [UInt8], _ body: (Item) -> Void) -> Int32 {
        let fd = (path + [0]).withUnsafeBytes {
            open($0.baseAddress!.assumingMemoryBound(to: CChar.self), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard fd >= 0 else { return errno }
        defer { close(fd) }

        var request = attrlist()
        request.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        request.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(bitPattern: ATTR_CMN_ERROR)
            | attrgroup_t(bitPattern: ATTR_CMN_NAME) | attrgroup_t(bitPattern: ATTR_CMN_DEVID)
            | attrgroup_t(bitPattern: ATTR_CMN_OBJTYPE) | attrgroup_t(bitPattern: ATTR_CMN_MODTIME)
            | attrgroup_t(bitPattern: ATTR_CMN_FLAGS) | attrgroup_t(bitPattern: ATTR_CMN_FILEID)
        request.dirattr = attrgroup_t(bitPattern: ATTR_DIR_MOUNTSTATUS)
        request.fileattr = attrgroup_t(bitPattern: ATTR_FILE_LINKCOUNT) | attrgroup_t(bitPattern: ATTR_FILE_ALLOCSIZE)

        while true {
            let count = getattrlistbulk(fd, &request, buffer, capacity, 0)
            if count == 0 { return 0 }
            if count < 0 {
                if errno == EINTR { continue }
                return errno
            }
            var entry = UnsafeRawPointer(buffer)
            for _ in 0..<count {
                let length = Int(entry.loadUnaligned(as: UInt32.self))
                if let item = parse(entry) { body(item) }
                entry += length
            }
        }
    }

    /// Attributes are packed in bit order, and only those flagged as returned are present.
    private func parse(_ entry: UnsafeRawPointer) -> Item? {
        var cursor = entry + 4
        func take<T>(_ type: T.Type) -> T {
            defer { cursor += MemoryLayout<T>.size }
            return cursor.loadUnaligned(as: type)
        }
        let returned = take(attribute_set_t.self)
        func has(_ bit: Int32, in group: attrgroup_t) -> Bool { group & attrgroup_t(bitPattern: bit) != 0 }

        if has(ATTR_CMN_ERROR, in: returned.commonattr), take(UInt32.self) != 0 { return nil }
        guard has(ATTR_CMN_NAME, in: returned.commonattr) else { return nil }
        let nameField = cursor
        let reference = take(attrreference_t.self)
        let nameStart = (nameField + Int(reference.attr_dataoffset)).assumingMemoryBound(to: UInt8.self)
        // The stored length includes the trailing NUL.
        var item = Item(name: UnsafeBufferPointer(start: nameStart, count: max(0, Int(reference.attr_length) - 1)))

        if has(ATTR_CMN_DEVID, in: returned.commonattr) { item.device = take(Int32.self) }
        if has(ATTR_CMN_OBJTYPE, in: returned.commonattr) { item.isDirectory = take(UInt32.self) == VDIR.rawValue }
        if has(ATTR_CMN_MODTIME, in: returned.commonattr) { item.modified = take(timespec.self).tv_sec }
        if has(ATTR_CMN_FLAGS, in: returned.commonattr) { item.isCloudOnly = take(UInt32.self) & UInt32(SF_DATALESS) != 0 }
        if has(ATTR_CMN_FILEID, in: returned.commonattr) { item.inode = take(UInt64.self) }
        if has(ATTR_DIR_MOUNTSTATUS, in: returned.dirattr) { item.isMountPoint = take(UInt32.self) != 0 }
        if has(ATTR_FILE_LINKCOUNT, in: returned.fileattr) { item.linkCount = take(UInt32.self) }
        if has(ATTR_FILE_ALLOCSIZE, in: returned.fileattr) { item.size = take(Int64.self) }
        return item
    }
}
