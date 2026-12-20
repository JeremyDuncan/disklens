import Foundation

/// Files and folders the user never wants DiskLens to remove. `TrashPolicy` consults
/// this, so it covers every tool as well as the final check before anything moves.
public final class ProtectedPaths: @unchecked Sendable {
    public static let shared = ProtectedPaths()
    private let lock = NSLock()
    private var keys: [String] = []

    public init() {}

    public func set(_ paths: [String]) {
        let keys = paths.map(Self.key)
        lock.withLock { self.keys = keys }
    }

    /// True for a protected item, anything inside it, and any folder that contains it.
    public func covers(_ path: String) -> Bool {
        let keys = lock.withLock { self.keys }
        guard !keys.isEmpty else { return false }
        let key = Self.key(path)
        return keys.contains { key == $0 || key.hasPrefix($0 + "/") || $0.hasPrefix(key == "/" ? key : key + "/") }
    }

    /// Resolves links in the enclosing folders but not the item itself, since removing a link
    /// leaves its target alone. Ignores case, as Mac disks normally do.
    private static func key(_ path: String) -> String {
        let parent = (path as NSString).deletingLastPathComponent, name = (path as NSString).lastPathComponent
        var resolved = path
        if let real = realpath(parent, nil) {
            resolved = (String(cString: real) as NSString).appendingPathComponent(name)
            free(real)
        }
        return resolved.precomposedStringWithCanonicalMapping.lowercased()
    }
}
