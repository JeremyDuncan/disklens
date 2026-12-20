import Foundation

/// A kind of clutter DiskLens knows how to find.
public struct CleanupRule: Identifiable, Sendable {
    public enum Source: Sendable {
        case children(of: String)                      // each item in the folder, separately
        case whole(String)                             // the folder itself
        case files(in: String, extensions: Set<String>)
    }
    public let id: String
    public let title: String
    public let detail: String
    public let symbol: String
    /// Only things apps rebuild by themselves start out selected.
    public let isSelectedByDefault: Bool
    public let sources: [Source]

    public static func standard(home: String = NSHomeDirectory(), library: String = "/Library") -> [CleanupRule] {
        [
            CleanupRule(id: "caches", title: "App caches", detail: "Temporary data that apps rebuild when they need it.",
                        symbol: "shippingbox", isSelectedByDefault: true,
                        sources: [.children(of: home + "/Library/Caches"), .children(of: library + "/Caches")]),
            CleanupRule(id: "logs", title: "Logs and crash reports", detail: "Useful only for troubleshooting past problems.",
                        symbol: "doc.text.magnifyingglass", isSelectedByDefault: true,
                        sources: [.children(of: home + "/Library/Logs"),
                                  .children(of: home + "/Library/Logs/DiagnosticReports"),
                                  .children(of: library + "/Logs")]),
            CleanupRule(id: "xcode", title: "Xcode build data", detail: "Rebuilt the next time you build each project.",
                        symbol: "hammer", isSelectedByDefault: true,
                        sources: [.children(of: home + "/Library/Developer/Xcode/DerivedData"),
                                  .children(of: home + "/Library/Developer/CoreSimulator/Caches")]),
            CleanupRule(id: "developer", title: "Developer tool caches",
                        detail: "Packages and models. Safe to remove, but tools may download them again.",
                        symbol: "terminal", isSelectedByDefault: false,
                        sources: [.children(of: home + "/.cache"), .whole(home + "/.npm/_cacache"),
                                  .whole(home + "/.gradle/caches"), .whole(home + "/.cargo/registry/cache"),
                                  .children(of: home + "/Library/Developer/Xcode/iOS DeviceSupport")]),
            CleanupRule(id: "installers", title: "Old installers", detail: "Disk images and installer packages in Downloads.",
                        symbol: "arrow.down.circle", isSelectedByDefault: false,
                        sources: [.files(in: home + "/Downloads", extensions: ["dmg", "pkg", "xip"])]),
            CleanupRule(id: "backups", title: "iPhone and iPad backups",
                        detail: "May be your only backup of a device. Check before removing.",
                        symbol: "iphone", isSelectedByDefault: false,
                        sources: [.children(of: home + "/Library/Application Support/MobileSync/Backup")]),
        ]
    }
}

public struct CleanupItem: Identifiable, Sendable, Hashable {
    public let path: String
    public let size: Int64
    public let fileCount: Int
    /// Newest change anywhere inside, so a folder in regular use never looks old.
    public let lastChanged: Date
    public var id: String { path }
    public var name: String { (path as NSString).lastPathComponent }

    public init(path: String, size: Int64, fileCount: Int, lastChanged: Date) {
        (self.path, self.size, self.fileCount, self.lastChanged) = (path, size, fileCount, lastChanged)
    }

    /// Measures a file or folder on disk. Nil if it doesn't exist.
    static func measure(_ path: String) async -> CleanupItem? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        guard info.st_mode & S_IFMT == S_IFDIR else {
            return CleanupItem(path: path, size: Int64(info.st_blocks) * 512, fileCount: 1,
                               lastChanged: Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec)))
        }
        let scanner = DiskScanner(path: path)
        _ = await scanner.run()
        let entry = scanner.tree.entry(FileTree.root)
        return CleanupItem(path: path, size: entry.size, fileCount: entry.fileCount,
                           lastChanged: scanner.tree.newestModification(in: FileTree.root))
    }
}

public struct CleanupGroup: Identifiable, Sendable {
    public let rule: CleanupRule
    public var items: [CleanupItem]
    public var id: String { rule.id }
}

public enum CleanupFinder {
    /// Folder names that hold real user data even when an app keeps them in its cache.
    /// JetBrains IDEs, for example, store Local History there.
    private static let valuableFolders = ["LocalHistory"]

    public static func find(_ rules: [CleanupRule], home: String = NSHomeDirectory()) async -> [CleanupGroup] {
        var groups: [CleanupGroup] = []
        // Folders that are a source themselves are not offered as an item of another source.
        let sourceFolders = Set(rules.flatMap(\.sources).map { source in
            switch source {
            case .children(let path), .files(let path, _): path
            case .whole: ""
            }
        })
        for rule in rules {
            var items: [CleanupItem] = []
            for source in rule.sources {
                if Task.isCancelled { return groups }
                items += await find(source, excluding: sourceFolders)
            }
            items = items.filter { TrashPolicy.refusal(for: $0.path, home: home) == nil }
            groups.append(CleanupGroup(rule: rule, items: items.sorted { $0.size > $1.size }))
        }
        return groups
    }

    private static func find(_ source: CleanupRule.Source, excluding: Set<String>) async -> [CleanupItem] {
        let path = switch source {
        case .children(let path), .whole(let path), .files(let path, _): path
        }
        // Never follow a link: the data would live somewhere we did not mean to clean.
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return [] }

        let scanner = DiskScanner(path: path)
        guard await scanner.run() else { return [] }
        let tree = scanner.tree

        func item(_ id: NodeID, at itemPath: String) -> CleanupItem? {
            let entry = tree.entry(id)
            guard entry.size > 0, FileManager.default.isDeletableFile(atPath: itemPath),
                  !tree.containsUnreadableFolder(in: id),
                  !valuableFolders.contains(where: { tree.containsFolder(named: $0, in: id) }) else { return nil }
            return CleanupItem(path: itemPath, size: entry.size, fileCount: entry.fileCount,
                               lastChanged: tree.newestModification(in: id))
        }

        if case .whole = source { return [item(FileTree.root, at: path)].compactMap { $0 } }
        return tree.children(of: FileTree.root, limit: .max).entries.compactMap { entry in
            let itemPath = path + "/" + entry.name
            guard !excluding.contains(itemPath) else { return nil }
            if case .files(_, let extensions) = source {
                guard !entry.isDirectory, extensions.contains((entry.name as NSString).pathExtension.lowercased()) else { return nil }
            } else if entry.name.hasPrefix("com.apple.") || entry.name.hasPrefix(".") {
                return nil  // macOS looks after its own caches
            }
            return item(entry.id, at: itemPath)
        }
    }
}
