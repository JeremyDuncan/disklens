import Foundation

public typealias NodeID = Int32

/// One file or folder. Kept to 40 bytes because a full disk has millions.
struct Node {
    var size: Int64 = 0
    var parent: NodeID = -1
    var firstChild: NodeID = -1
    var childCount: Int32 = 0
    var fileCount: Int32 = 0
    var nameOffset: UInt32 = 0
    var modified: UInt32 = 0
    var nameLength: UInt16 = 0
    var category: FileCategory = .other
    var flags: UInt8 = 0

    static let directory: UInt8 = 1
    static let removed: UInt8 = 2
    static let unreadable: UInt8 = 4

    var isDirectory: Bool { flags & Node.directory != 0 }
    var isRemoved: Bool { flags & Node.removed != 0 }
}

public struct Entry: Identifiable, Sendable, Hashable {
    public let id: NodeID
    public let name: String
    public let size: Int64
    public let fileCount: Int
    public let modified: Date?
    public let isDirectory: Bool
    public let isUnreadable: Bool
    public let category: FileCategory
}

public struct CategoryTotal: Identifiable, Sendable {
    public let category: FileCategory
    public var size: Int64
    public var count: Int
    public var id: UInt8 { category.rawValue }
}

public struct ExtensionTotal: Identifiable, Sendable {
    public let ext: PackedExtension
    public var size: Int64
    public var count: Int
    public var id: UInt64 { ext.raw }
    public var label: String { ext == .none ? "No extension" : ".\(ext.text)" }
}

public struct Summary: Sendable {
    public var categories: [CategoryTotal] = []
    public var extensions: [ExtensionTotal] = []
    public var largest: [Entry] = []
    public init() {}
}

/// The scan result. Siblings are stored contiguously, and folder totals are kept
/// up to date on every append, so it can be read at any moment during a scan.
/// All access goes through a read/write lock; methods must not nest locks.
public final class FileTree: @unchecked Sendable {
    public static let root: NodeID = 0
    public let rootPath: String

    private(set) var nodes: [Node] = []
    private(set) var names: [UInt8] = []
    private let lock: UnsafeMutablePointer<pthread_rwlock_t>

    public init(rootPath: String, expectedCount: Int = 0) {
        self.rootPath = rootPath
        lock = .allocate(capacity: 1)
        pthread_rwlock_init(lock, nil)
        nodes.reserveCapacity(expectedCount)
        let name = Array((rootPath == "/" ? "/" : (rootPath as NSString).lastPathComponent).utf8)
        names = name
        nodes.append(Node(nameLength: UInt16(name.count), flags: Node.directory))
    }

    deinit {
        pthread_rwlock_destroy(lock)
        lock.deallocate()
    }

    func reading<T>(_ body: () throws -> T) rethrows -> T {
        pthread_rwlock_rdlock(lock)
        defer { pthread_rwlock_unlock(lock) }
        return try body()
    }

    private func writing<T>(_ body: () throws -> T) rethrows -> T {
        pthread_rwlock_wrlock(lock)
        defer { pthread_rwlock_unlock(lock) }
        return try body()
    }

    // MARK: Building

    /// Appends all children of `parent` at once. Name offsets are relative to `childNames`.
    func append(children: [Node], names childNames: [UInt8], to parent: NodeID) -> NodeID {
        writing {
            let base = NodeID(nodes.count)
            let nameBase = UInt32(names.count)
            names.append(contentsOf: childNames)
            var size: Int64 = 0
            var files: Int32 = 0
            for var child in children {
                child.parent = parent
                child.nameOffset += nameBase
                size += child.size
                files += child.fileCount
                nodes.append(child)
            }
            nodes[Int(parent)].firstChild = base
            nodes[Int(parent)].childCount = Int32(children.count)
            addToAncestors(from: parent, size: size, files: files)
            return base
        }
    }

    func markUnreadable(_ id: NodeID) {
        writing { nodes[Int(id)].flags |= Node.unreadable }
    }

    /// Takes an item out of the totals after it was moved to the Trash.
    public func remove(_ id: NodeID) {
        writing {
            let node = nodes[Int(id)]
            guard id != FileTree.root, !node.isRemoved else { return }
            nodes[Int(id)].flags |= Node.removed
            addToAncestors(from: node.parent, size: -node.size, files: -node.fileCount)
        }
    }

    private func addToAncestors(from id: NodeID, size: Int64, files: Int32) {
        guard size != 0 || files != 0 else { return }
        var current = id
        while current >= 0 {
            nodes[Int(current)].size += size
            nodes[Int(current)].fileCount += files
            current = nodes[Int(current)].parent
        }
    }

    // MARK: Reading

    public var count: Int { reading { nodes.count } }

    func name(of node: Node) -> String {
        let start = Int(node.nameOffset)
        return String(decoding: names[start..<start + Int(node.nameLength)], as: UTF8.self)
    }

    func makeEntry(_ id: NodeID) -> Entry {
        let node = nodes[Int(id)]
        return Entry(
            id: id, name: name(of: node), size: node.size, fileCount: Int(node.fileCount),
            modified: node.modified == 0 ? nil : Date(timeIntervalSince1970: TimeInterval(node.modified)),
            isDirectory: node.isDirectory, isUnreadable: node.flags & Node.unreadable != 0,
            category: node.category)
    }

    public func entry(_ id: NodeID) -> Entry { reading { makeEntry(id) } }

    /// The item followed by each enclosing folder up to the scan root.
    public func lineage(of id: NodeID) -> [NodeID] {
        reading {
            var result: [NodeID] = []
            var current = id
            while current >= 0 {
                result.append(current)
                current = nodes[Int(current)].parent
            }
            return result
        }
    }

    public func path(of id: NodeID) -> String {
        let parts = reading { () -> [String] in
            var parts: [String] = []
            var current = id
            while current > 0 {
                parts.append(name(of: nodes[Int(current)]))
                current = nodes[Int(current)].parent
            }
            return parts.reversed()
        }
        if parts.isEmpty { return rootPath }
        return (rootPath == "/" ? "" : rootPath) + "/" + parts.joined(separator: "/")
    }

    /// The largest children of a folder, plus how many there are in total.
    public func children(of id: NodeID, limit: Int = 2000) -> (entries: [Entry], total: Int) {
        reading {
            let ids = childIDs(of: id).sorted { nodes[Int($0)].size > nodes[Int($1)].size }
            return (ids.prefix(limit).map(makeEntry), ids.count)
        }
    }

    private func childIDs(of id: NodeID) -> [NodeID] {
        let node = nodes[Int(id)]
        guard node.childCount > 0 else { return [] }
        return (node.firstChild..<node.firstChild + node.childCount).filter { !nodes[Int($0)].isRemoved }
    }

    /// Visits every live descendant. Must be called while holding the read lock.
    private func forEachDescendant(of id: NodeID, _ body: (NodeID, Node) -> Void) {
        var pending = [id]
        while let current = pending.popLast() {
            let parent = nodes[Int(current)]
            guard parent.childCount > 0 else { continue }
            for child in parent.firstChild..<parent.firstChild + parent.childCount {
                let node = nodes[Int(child)]
                if node.isRemoved { continue }
                body(child, node)
                if node.childCount > 0 { pending.append(child) }
            }
        }
    }

    /// Drops items that sit inside another item of the set, so nothing is counted or deleted twice.
    public func topLevel(_ ids: Set<NodeID>) -> [NodeID] {
        reading {
            ids.filter { id in
                var current = nodes[Int(id)].parent
                while current >= 0 {
                    if ids.contains(current) { return false }
                    current = nodes[Int(current)].parent
                }
                return true
            }
            .sorted { nodes[Int($0)].size > nodes[Int($1)].size }
        }
    }

    /// The latest modification date of an item or anything inside it.
    public func newestModification(in id: NodeID) -> Date {
        reading {
            var newest = nodes[Int(id)].modified
            forEachDescendant(of: id) { _, node in newest = max(newest, node.modified) }
            return Date(timeIntervalSince1970: TimeInterval(newest))
        }
    }

    /// Whether a folder with exactly this name exists at or below an item.
    func containsFolder(named name: String, in id: NodeID) -> Bool {
        reading {
            var found = nodes[Int(id)].isDirectory && self.name(of: nodes[Int(id)]) == name
            forEachDescendant(of: id) { _, node in
                if !found, node.isDirectory, Int(node.nameLength) == name.utf8.count, self.name(of: node) == name { found = true }
            }
            return found
        }
    }

    func containsUnreadableFolder(in id: NodeID) -> Bool {
        reading {
            var found = nodes[Int(id)].flags & Node.unreadable != 0
            forEachDescendant(of: id) { _, node in if node.flags & Node.unreadable != 0 { found = true } }
            return found
        }
    }

    /// Totals by type and extension below a folder, plus its largest files
    /// (optionally of a single category).
    public func summarize(_ id: NodeID, largestIn filter: FileCategory? = nil, limit: Int = 200) -> Summary {
        reading {
            var categories = FileCategory.allCases.map { CategoryTotal(category: $0, size: 0, count: 0) }
            var extensions: [PackedExtension: ExtensionTotal] = [:]
            var top = TopItems(limit: limit)
            names.withUnsafeBufferPointer { bytes in
                forEachDescendant(of: id) { child, node in
                    guard !node.isDirectory else { return }
                    let slot = Int(node.category.rawValue)
                    categories[slot].size += node.size
                    categories[slot].count += 1
                    let start = Int(node.nameOffset)
                    let ext = PackedExtension(fileName: UnsafeBufferPointer(rebasing: bytes[start..<start + Int(node.nameLength)]))
                    extensions[ext, default: ExtensionTotal(ext: ext, size: 0, count: 0)].size += node.size
                    extensions[ext]!.count += 1
                    if filter == nil || filter == node.category { top.insert(child, size: node.size) }
                }
            }
            var summary = Summary()
            summary.categories = categories.filter { $0.count > 0 }.sorted { $0.size > $1.size }
            summary.extensions = Array(extensions.values.sorted { $0.size > $1.size }.prefix(40))
            summary.largest = top.sorted().map(makeEntry)
            return summary
        }
    }

    /// Case-insensitive name search, largest matches first.
    public func search(_ query: String, limit: Int = 500) -> [Entry] {
        let needle = Array(query.lowercased().utf8)
        guard !needle.isEmpty else { return [] }
        return reading {
            var top = TopItems(limit: limit)
            names.withUnsafeBufferPointer { bytes in
                forEachDescendant(of: FileTree.root) { child, node in
                    let start = Int(node.nameOffset)
                    let last = Int(node.nameLength) - needle.count
                    guard last >= 0 else { return }
                    for offset in 0...last {
                        var index = 0
                        while index < needle.count {
                            var byte = bytes[start + offset + index]
                            if byte >= 0x41 && byte <= 0x5A { byte += 0x20 }
                            if byte != needle[index] { break }
                            index += 1
                        }
                        if index == needle.count {
                            top.insert(child, size: node.size)
                            return
                        }
                    }
                }
            }
            return top.sorted().map(makeEntry)
        }
    }
}

/// Keeps the largest N items without sorting everything.
private struct TopItems {
    let limit: Int
    private var items: [(id: NodeID, size: Int64)] = []
    private var threshold: Int64 = -1

    init(limit: Int) { self.limit = limit }

    mutating func insert(_ id: NodeID, size: Int64) {
        guard size > threshold else { return }
        items.append((id, size))
        if items.count >= limit * 8 { trim() }
    }

    private mutating func trim() {
        items.sort { $0.size > $1.size }
        items.removeLast(items.count - limit)
        threshold = items.last?.size ?? -1
    }

    func sorted() -> [NodeID] {
        items.sorted { $0.size > $1.size }.prefix(limit).map(\.id)
    }
}
