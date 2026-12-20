import CryptoKit
import Foundation

/// Folder sizes from one finished scan.
public struct Snapshot: Codable, Sendable, Identifiable {
    public let root: String
    public let date: Date
    public let total: Int64
    /// Folders that couldn't be read. If this differs a lot, sizes aren't comparable.
    public let unreadable: Int
    /// Sizes of folders above `minimumSize`, by path.
    public let folders: [String: Int64]
    public var id: Date { date }

    static let minimumSize: Int64 = 5_000_000

    public init(root: String, date: Date, total: Int64, unreadable: Int, folders: [String: Int64]) {
        (self.root, self.date, self.total, self.unreadable, self.folders) = (root, date, total, unreadable, folders)
    }

    public init(tree: FileTree, unreadable: Int, date: Date = .now) {
        let folders = tree.reading { () -> [String: Int64] in
            var result: [String: Int64] = [:]
            var pending: [(NodeID, String)] = [(FileTree.root, tree.rootPath)]
            while let (id, path) = pending.popLast() {
                let node = tree.nodes[Int(id)]
                result[path] = node.size
                guard node.childCount > 0 else { continue }
                for child in node.firstChild..<node.firstChild + node.childCount {
                    let entry = tree.nodes[Int(child)]
                    if entry.isDirectory, !entry.isRemoved, entry.size >= Self.minimumSize {
                        pending.append((child, (path == "/" ? "" : path) + "/" + tree.name(of: entry)))
                    }
                }
            }
            return result
        }
        self.init(root: tree.rootPath, date: date, total: folders[tree.rootPath] ?? 0, unreadable: unreadable, folders: folders)
    }

    public struct Change: Identifiable, Sendable {
        public let path: String
        public let delta: Int64
        public let size: Int64
        public var id: String { path }
    }

    /// Where the difference comes from. Each byte is attributed to the deepest folder
    /// that explains it, so entries never overlap.
    public func changes(since old: Snapshot, threshold: Int64 = 20_000_000) -> [Change] {
        var children: [String: [String]] = [:]
        for path in Set(folders.keys).union(old.folders.keys) where path != root {
            let parent = (path as NSString).deletingLastPathComponent
            children[parent, default: []].append(path)
        }
        func delta(_ path: String) -> Int64 { (folders[path] ?? 0) - (old.folders[path] ?? 0) }

        var result: [Change] = []
        var pending = [root]
        while let path = pending.popLast() {
            var rest = delta(path)
            for child in children[path] ?? [] {
                // Opposite changes can cancel out in the parent, so look inside regardless of its total.
                let change = delta(child)
                if abs(change) >= threshold || children[child] != nil { pending.append(child) }
                if abs(change) >= threshold || children[child] != nil { rest -= change }
            }
            if abs(rest) >= threshold {
                result.append(Change(path: path, delta: rest, size: folders[path] ?? 0))
            }
        }
        return result.sorted { abs($0.delta) > abs($1.delta) }
    }
}

public struct SnapshotStore: Sendable {
    private let directory: URL
    private let limit = 20

    public init(directory: URL = URL.applicationSupportDirectory.appending(path: "DiskLens/Snapshots")) {
        self.directory = directory
    }

    private func folder(for root: String) -> URL {
        let key = SHA256.hash(data: Data(root.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        return directory.appending(path: key)
    }

    private func files(in folder: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "snapshot" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    public func save(_ snapshot: Snapshot) throws {
        let folder = folder(for: snapshot.root)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try (encoder.encode(snapshot) as NSData).compressed(using: .lzfse) as Data
        let name = String(format: "%015.0f.snapshot", snapshot.date.timeIntervalSince1970 * 1000)
        try data.write(to: folder.appending(path: name), options: .atomic)
        for old in files(in: folder).dropFirst(limit) { try? FileManager.default.removeItem(at: old) }
    }

    /// Newest first.
    public func load(root: String) -> [Snapshot] { files(in: folder(for: root)).compactMap(read) }

    /// The newest snapshot of each scanned location, newest first.
    public func latest() -> [Snapshot] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return folders.compactMap { files(in: $0).first.flatMap(read) }.sorted { $0.date > $1.date }
    }

    public func deleteAll() throws {
        if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
    }

    private func read(_ url: URL) -> Snapshot? {
        guard let data = try? Data(contentsOf: url), let plain = try? (data as NSData).decompressed(using: .lzfse) as Data else { return nil }
        return try? PropertyListDecoder().decode(Snapshot.self, from: plain)
    }
}

public enum LowSpacePolicy {
    /// Alerts when space is low, then at most once a day until it recovers.
    public static func shouldAlert(free: Int64, threshold: Int64, lastAlert: Date?, now: Date = .now) -> Bool {
        guard free < threshold else { return false }
        return lastAlert.map { now.timeIntervalSince($0) >= 86_400 } ?? true
    }
}
