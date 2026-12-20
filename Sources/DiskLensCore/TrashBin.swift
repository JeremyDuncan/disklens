import Foundation

/// The user's Trash folders: one in the home folder, and one on each other disk.
/// This is the only code in DiskLens that deletes files permanently.
public struct TrashBin: Sendable {
    public struct Contents: Sendable {
        public var items: [CleanupItem] = []
        /// macOS hides the Trash from apps without Full Disk Access.
        public var isBlocked = false
        public var size: Int64 { items.reduce(0) { $0 + $1.size } }
    }

    public struct Outcome: Sendable {
        public var deleted = 0
        public var freed: Int64 = 0
        public var failures: [(name: String, reason: String)] = []
    }

    public let folders: [String]

    public init(folders: [String]) { self.folders = folders }

    public static func standard(volumes: [String], home: String = NSHomeDirectory()) -> TrashBin {
        TrashBin(folders: [home + "/.Trash"] + volumes.filter { $0 != "/" }.map { "\($0)/.Trashes/\(getuid())" })
    }

    public func contents() async -> Contents {
        var result = Contents()
        for folder in folders where Self.isRealFolder(folder) {
            let scanner = DiskScanner(path: folder)
            _ = await scanner.run()
            let tree = scanner.tree
            if tree.entry(FileTree.root).isUnreadable {
                result.isBlocked = true
                continue
            }
            result.items += tree.children(of: FileTree.root, limit: .max).entries.filter { $0.name != ".DS_Store" }.map {
                CleanupItem(path: folder + "/" + $0.name, size: $0.size, fileCount: $0.fileCount,
                            lastChanged: tree.newestModification(in: $0.id))
            }
        }
        result.items.sort { $0.size > $1.size }
        return result
    }

    /// Permanently deletes exactly these items, so anything trashed after the user
    /// confirmed is kept. Refuses paths that are not directly inside a Trash folder.
    public func delete(_ items: [CleanupItem]) -> Outcome {
        var outcome = Outcome()
        for item in items {
            let parent = (item.path as NSString).deletingLastPathComponent
            guard folders.contains(parent), Self.isRealFolder(parent), item.name != "..", item.name != "." else {
                outcome.failures.append((item.name, "It isn't in the Trash."))
                continue
            }
            do {
                try FileManager.default.removeItem(atPath: item.path)
                outcome.deleted += 1
                outcome.freed += item.size
            } catch {
                outcome.failures.append((item.name, error.localizedDescription))
            }
        }
        return outcome
    }

    /// False for links, which could point anywhere.
    private static func isRealFolder(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }
}
