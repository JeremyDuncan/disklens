import CoreServices
import Foundation

public struct StaleItem: Identifiable, Sendable {
    public let item: CleanupItem
    public let title: String
    /// The most recent sign of use: opened, changed, or added to its folder.
    public let lastUsed: Date
    public var id: String { item.path }
}

public struct StaleGroup: Identifiable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case downloads = "Downloads", installers = "Installers", screenshots = "Screenshots and screen recordings"
        case messages = "Messages attachments", mail = "Mail attachments you opened", backups = "iPhone and iPad backups"

        public var caution: String {
            switch self {
            case .downloads: "Files and folders still sitting in Downloads."
            case .installers: "Not needed once the app is installed."
            case .screenshots: "On your Desktop and in Documents, Downloads and Pictures."
            case .messages: "1 MB and up. They disappear from your conversations on this Mac."
            case .mail: "Copies made when you opened them. The emails keep theirs."
            case .backups: "May be your only backup of a device."
            }
        }
    }
    public let kind: Kind
    public var items: [StaleItem]
    public var id: String { kind.rawValue }

    public init(kind: Kind, items: [StaleItem]) { (self.kind, self.items) = (kind, items) }
}

public enum StaleFinder {
    private static let installerTypes: Set<String> = ["dmg", "pkg", "mpkg", "xip", "iso"]
    private static let captureTypes: Set<String> = ["png", "jpg", "jpeg", "heic", "tiff", "gif", "pdf", "mov", "mp4"]

    /// - Parameter screenshotFolder: where the user told macOS to save screenshots, if not the Desktop.
    public static func find(home: String = NSHomeDirectory(), screenshotFolder: String? = nil) async -> [StaleGroup] {
        var found: [StaleGroup.Kind: [StaleItem]] = [:]
        var claimed = Set<String>()
        func add(_ kind: StaleGroup.Kind, _ path: String, title: String? = nil, date: Date? = nil) async {
            guard !claimed.contains(path), TrashPolicy.refusal(for: path, home: home) == nil,
                  let item = await CleanupItem.measure(path), item.size > 0 else { return }
            claimed.insert(path)
            found[kind, default: []].append(StaleItem(item: item, title: title ?? item.name, lastUsed: date ?? lastUse(of: item)))
        }

        let downloads = home + "/Downloads"
        var captures = ["Desktop", "Documents", "Downloads", "Pictures", "Pictures/Screenshots"].map { home + "/" + $0 }
        if let screenshotFolder, !captures.contains(screenshotFolder) { captures.append(screenshotFolder) }
        for folder in captures {
            for path in children(of: folder) where isScreenCapture(path) { await add(.screenshots, path) }
        }
        for path in children(of: downloads) {
            await add(installerTypes.contains((path as NSString).pathExtension.lowercased()) ? .installers : .downloads, path)
        }
        for path in children(of: home + "/Library/Containers/com.apple.mail/Data/Library/Mail Downloads") { await add(.mail, path) }

        let attachments = home + "/Library/Messages/Attachments"
        if FileManager.default.fileExists(atPath: attachments) {
            let scanner = DiskScanner(path: attachments)
            if await scanner.run() {
                for id in scanner.tree.personalFiles(minSize: 1_000_000) { await add(.messages, scanner.tree.path(of: id)) }
            }
        }
        for path in children(of: home + "/Library/Application Support/MobileSync/Backup") {
            // Without its Info.plist a backup is only a long code, so use the device's name.
            let info = FileManager.default.contents(atPath: path + "/Info.plist")
                .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
            await add(.backups, path, title: info?["Device Name"] as? String, date: info?["Last Backup Date"] as? Date)
        }
        return StaleGroup.Kind.allCases.compactMap { kind in
            found[kind].map { StaleGroup(kind: kind, items: $0.sorted { $0.item.size > $1.item.size }) }
        }
    }

    private static func children(of folder: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { !$0.hasPrefix(".") }.sorted().map { folder + "/" + $0 }
    }

    private static func lastUse(of item: CleanupItem) -> Date {
        let url = URL(filePath: item.path)
        let added = (try? url.resourceValues(forKeys: [.addedToDirectoryDateKey]))?.addedToDirectoryDate
        let opened = MDItemCreateWithURL(nil, url as CFURL).flatMap { MDItemCopyAttribute($0, kMDItemLastUsedDate) as? Date }
        return [item.lastChanged, added, opened].compactMap { $0 }.max() ?? item.lastChanged
    }

    /// macOS marks its captures, whatever language the name is in. Copies can lose the mark, so check the name too.
    private static func isScreenCapture(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        guard captureTypes.contains((name as NSString).pathExtension.lowercased()) else { return false }
        return getxattr(path, "com.apple.metadata:kMDItemIsScreenCapture", nil, 0, 0, XATTR_NOFOLLOW) > 0
            || ["Screenshot 20", "Screen Shot 20", "Screen Recording 20"].contains(where: name.hasPrefix)
    }
}
