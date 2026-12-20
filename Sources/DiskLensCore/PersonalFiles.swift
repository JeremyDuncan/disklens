import CoreServices
import Foundation

/// Which folders hold loose files a person manages, as opposed to the insides of
/// apps, libraries and tools, where deleting one file can break the whole.
enum PersonalFiles {
    private static let packages: Set<String> = [
        "app", "framework", "bundle", "plugin", "kext", "xpc", "appex", "photoslibrary", "photolibrary", "aplibrary",
        "musiclibrary", "tvlibrary", "imovielibrary", "fcpbundle", "theater", "band", "logicx", "xcodeproj", "xcworkspace",
        "xcarchive", "rtfd", "pages", "numbers", "key", "utm", "pvm", "vmwarevm", "vbox", "sparsebundle", "backupdb", "lrdata", "lrlibrary",
        "scriv", "dsym", "docset", "bzvol",
    ]

    static func skips(folder name: String) -> Bool {
        name.hasPrefix(".") || name == "Library" || name == "node_modules"
            || packages.contains((name as NSString).pathExtension.lowercased())
    }
}

extension FileTree {
    /// Personal files of at least `minSize` bytes on disk, largest first.
    func personalFiles(minSize: Int64) -> [NodeID] {
        reading {
            var found: [NodeID] = []
            var pending = [FileTree.root]
            while let current = pending.popLast() {
                let folder = nodes[Int(current)]
                guard folder.childCount > 0 else { continue }
                for id in folder.firstChild..<folder.firstChild + folder.childCount {
                    let node = nodes[Int(id)]
                    if node.isRemoved || node.size < minSize { continue }  // a small folder can't hold a large file
                    if !node.isDirectory {
                        found.append(id)
                    } else if !PersonalFiles.skips(folder: name(of: node)) {
                        pending.append(id)
                    }
                }
            }
            return found.sorted { nodes[Int($0)].size > nodes[Int($1)].size }
        }
    }
}

// MARK: - Large files nobody has opened lately

public struct OldFile: Identifiable, Sendable {
    public let item: CleanupItem
    /// When macOS last recorded the file being opened; nil if it has no record.
    public let lastOpened: Date?
    /// The most recent sign of use: opened, changed, or added to its folder.
    public let lastUsed: Date
    public var id: String { item.path }
}

public enum OldFileFinder {
    public static func find(in tree: FileTree, minSize: Int64 = 100_000_000, limit: Int = 1000) -> [OldFile] {
        tree.personalFiles(minSize: minSize).prefix(limit).compactMap { id in
            let path = tree.path(of: id)
            let url = URL(filePath: path)
            guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .addedToDirectoryDateKey, .creationDateKey]),
                  TrashPolicy.refusal(for: path) == nil else { return nil }
            let opened = MDItemCreateWithURL(nil, url as CFURL).flatMap { MDItemCopyAttribute($0, kMDItemLastUsedDate) as? Date }
            let dates = [opened, values.contentModificationDate, values.addedToDirectoryDate, values.creationDate].compactMap { $0 }
            let entry = tree.entry(id)
            return OldFile(item: CleanupItem(path: path, size: entry.size, fileCount: 1, lastChanged: values.contentModificationDate ?? .now),
                           lastOpened: opened, lastUsed: dates.max() ?? .now)
        }
    }
}

// MARK: - Rebuildable folders in code projects

public struct Project: Identifiable, Sendable {
    public let path: String
    /// Newest change to the project's own files, ignoring the rebuildable folders.
    public let lastActivity: Date
    public let items: [CleanupItem]

    public init(path: String, lastActivity: Date, items: [CleanupItem]) {
        (self.path, self.lastActivity, self.items) = (path, lastActivity, items)
    }

    public var id: String { path }
    public var name: String { (path as NSString).lastPathComponent }
    public var size: Int64 { items.reduce(0) { $0 + $1.size } }
}

public enum ProjectFinder {
    /// A folder counts only when the file that can recreate it sits beside it.
    private static let recipes: [String: [String]] = [
        "node_modules": ["package.json"],
        ".next": ["package.json"],
        "target": ["Cargo.toml"],
        "Pods": ["Podfile"],
        ".build": ["Package.swift"],
        "build": ["build.gradle", "build.gradle.kts", "pubspec.yaml"],
        ".gradle": ["build.gradle", "build.gradle.kts"],
    ]

    public static func find(in tree: FileTree) -> [Project] {
        tree.reading {
            func children(_ id: NodeID) -> [(id: NodeID, name: String, isFolder: Bool)] {
                let node = tree.nodes[Int(id)]
                guard node.childCount > 0 else { return [] }
                return (node.firstChild..<node.firstChild + node.childCount).compactMap {
                    let child = tree.nodes[Int($0)]
                    return child.isRemoved ? nil : ($0, tree.name(of: child), child.isDirectory)
                }
            }

            var rebuildable: [NodeID: [NodeID]] = [:]
            var all = Set<NodeID>()
            var pending = [FileTree.root]
            while let current = pending.popLast() {
                let entries = children(current)
                let files = Set(entries.lazy.filter { !$0.isFolder }.map(\.name))
                for entry in entries where entry.isFolder {
                    var match: NodeID?
                    if recipes[entry.name]?.contains(where: files.contains) == true {
                        match = entry.id
                    } else if entry.name == "venv" || entry.name == ".venv" {
                        let hasRecipe = !files.isDisjoint(with: ["requirements.txt", "pyproject.toml", "Pipfile", "setup.py"])
                        if hasRecipe, children(entry.id).contains(where: { $0.name == "pyvenv.cfg" }) { match = entry.id }
                    } else if entry.name == "vendor", files.contains("Gemfile.lock") {
                        match = children(entry.id).first { $0.name == "bundle" && $0.isFolder }?.id
                    }
                    if let match {
                        if tree.nodes[Int(match)].size > 0 { rebuildable[current, default: []].append(match) }
                        all.insert(match)
                    }
                    if match != entry.id, !PersonalFiles.skips(folder: entry.name) { pending.append(entry.id) }
                }
            }

            return rebuildable.map { project, folders in
                var newest: UInt32 = 0
                var stack = [project]
                while let current = stack.popLast() {
                    for entry in children(current) {
                        if entry.isFolder {
                            if !all.contains(entry.id) { stack.append(entry.id) }
                        } else if entry.name != ".DS_Store" {
                            newest = max(newest, tree.nodes[Int(entry.id)].modified)
                        }
                    }
                }
                let path = pathWithoutLock(project, in: tree)
                let activity = Date(timeIntervalSince1970: TimeInterval(newest))
                let items = folders.map { id in
                    let node = tree.nodes[Int(id)]
                    let relative = pathWithoutLock(id, in: tree)
                    return CleanupItem(path: relative, size: node.size, fileCount: Int(node.fileCount), lastChanged: activity)
                }
                return Project(path: path, lastActivity: activity, items: items.sorted { $0.size > $1.size })
            }
            .sorted { $0.size > $1.size }
        }
    }

    private static func pathWithoutLock(_ id: NodeID, in tree: FileTree) -> String {
        var parts: [String] = []
        var current = id
        while current > 0 {
            parts.append(tree.name(of: tree.nodes[Int(current)]))
            current = tree.nodes[Int(current)].parent
        }
        return ([tree.rootPath == "/" ? "" : tree.rootPath] + parts.reversed()).joined(separator: "/")
    }
}
