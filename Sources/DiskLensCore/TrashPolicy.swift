import Foundation

/// Decides which items DiskLens refuses to move to the Trash.
public enum TrashPolicy {
    private static let protectedTrees = ["/System", "/bin", "/sbin", "/usr", "/dev", "/cores", "/private/etc", "/private/var/db", "/private/var/vm"]
    private static let protectedItems: Set<String> = [
        "/", "/Applications", "/Library", "/Users", "/Users/Shared", "/Volumes", "/opt", "/private", "/private/var",
        "/private/tmp", "/private/var/folders", "/usr/local", "/etc", "/var", "/tmp", "/home",
    ]
    private static let protectedInHome: Set<String> = [
        "Applications", "Desktop", "Documents", "Downloads", "Library", "Movies", "Music", "Pictures", "Public",
        ".Trash", ".ssh", "Library/Application Support", "Library/Containers", "Library/Group Containers",
        "Library/Keychains", "Library/Mobile Documents", "Library/Preferences", "Library/CloudStorage",
    ]

    /// Nil when the item may be trashed, otherwise the reason it may not.
    public static func refusal(for path: String, home: String = NSHomeDirectory()) -> String? {
        if ProtectedPaths.shared.covers(path) { return "It is, contains, or is inside something on your Protected list." }
        if protectedItems.contains(path) { return "This folder is part of macOS." }
        if !path.hasPrefix("/usr/local/"),
           protectedTrees.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) {
            return "This item is part of macOS."
        }
        let parts = path.split(separator: "/")
        if parts.count == 2, parts[0] == "Users" { return "This is a user's home folder." }
        if parts.count == 2, parts[0] == "Volumes" { return "This is a disk, not a folder." }
        if path == home { return "This is your home folder." }
        if path.hasPrefix(home + "/") {
            let relative = String(path.dropFirst(home.count + 1))
            if protectedInHome.contains(relative) { return "macOS and your apps rely on this folder. Choose items inside it instead." }
            if relative.hasPrefix(".Trash/") { return "This item is already in the Trash." }
        }
        return nil
    }
}
