import Foundation

public struct InstalledApp: Identifiable, Sendable, Hashable {
    public let path: String
    public let name: String
    public let bundleID: String
    public var id: String { path }

    public init(path: String, name: String, bundleID: String) {
        (self.path, self.name, self.bundleID) = (path, name, bundleID)
    }
}

public struct RelatedItem: Identifiable, Sendable {
    public let item: CleanupItem
    /// Named after the app's unique identifier, rather than something other apps might share.
    public let isCertain: Bool
    public var id: String { item.path }
}

public enum Uninstaller {
    private static let folders = [
        "Application Support", "Caches", "Preferences", "Containers", "Group Containers", "Saved Application State",
        "HTTPStorages", "WebKit", "Logs", "LaunchAgents", "Application Scripts",
    ]

    /// Apps in these folders and one level of subfolders. macOS's own apps are left out.
    public static func installedApps(in roots: [String] = ["/Applications", NSHomeDirectory() + "/Applications"]) -> [InstalledApp] {
        func apps(in folder: String, depth: Int) -> [InstalledApp] {
            (names(in: folder)).flatMap { name -> [InstalledApp] in
                let path = folder + "/" + name
                guard name.hasSuffix(".app") else {
                    return depth > 0 && !name.hasPrefix(".") && isRealFolder(path) ? apps(in: path, depth: depth - 1) : []
                }
                guard let id = bundleID(of: path), !id.lowercased().hasPrefix("com.apple.") else { return [] }
                return [InstalledApp(path: path, name: String(name.dropLast(4)), bundleID: id)]
            }
        }
        return roots.flatMap { apps(in: $0, depth: 1) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Files in the user's Library that belong to an app.
    public static func relatedItems(to app: InstalledApp, among apps: [InstalledApp], home: String = NSHomeDirectory()) async -> [RelatedItem] {
        let id = app.bundleID.lowercased()
        guard isReverseDNS(id, parts: 2) else { return [] }
        // A second copy of the app still needs its files.
        guard !apps.contains(where: { $0.path != app.path && $0.bundleID.lowercased() == id }) else { return [] }
        // "com.google.Chrome" must not claim the files of "com.google.Chrome.canary".
        let longerIDs = apps.map { $0.bundleID.lowercased() }.filter { $0.hasPrefix(id + ".") }
        let nameIsShared = apps.contains { $0.path != app.path && $0.name.lowercased() == app.name.lowercased() }

        var result: [RelatedItem] = []
        for folder in folders {
            for name in names(in: "\(home)/Library/\(folder)") {
                let lower = name.lowercased()
                func belongs(to id: String) -> Bool { lower == id || lower.hasPrefix(id + ".") }
                var certain: Bool?
                if folder == "Group Containers" {
                    // Shared by all apps from one developer, so never certain.
                    if lower.hasSuffix("." + id) || lower.contains("." + id + ".") { certain = false }
                } else if belongs(to: id), !longerIDs.contains(where: belongs) {
                    certain = true
                } else if ["Application Support", "Caches", "Logs"].contains(folder), lower == app.name.lowercased(), !nameIsShared {
                    certain = false
                }
                let path = "\(home)/Library/\(folder)/\(name)"
                if let certain, TrashPolicy.refusal(for: path, home: home) == nil, let item = await CleanupItem.measure(path) {
                    result.append(RelatedItem(item: item, isCertain: certain))
                }
            }
        }
        return result.sorted { ($0.isCertain ? 1 : 0, $0.item.size) > ($1.isCertain ? 1 : 0, $1.item.size) }
    }

    /// Library files that look like they belong to apps no longer installed. Cautious:
    /// skips anything from a developer who still has an app on this Mac.
    public static func leftovers(installed: [InstalledApp], home: String = NSHomeDirectory(),
                                 isKnown: (String) -> Bool = { _ in false }) async -> [CleanupItem] {
        let developers = Set(installed.compactMap { developer(of: $0.bundleID) })
        var result: [CleanupItem] = []
        for folder in folders where !["Group Containers", "LaunchAgents", "Logs"].contains(folder) {
            for name in names(in: "\(home)/Library/\(folder)") {
                var id = name
                for suffix in [".plist", ".savedState", ".binarycookies"] where id.hasSuffix(suffix) { id.removeLast(suffix.count) }
                guard isReverseDNS(id, parts: 3), let developer = developer(of: id), developer != "com.apple",
                      !developers.contains(developer), !isKnown(id) else { continue }
                let path = "\(home)/Library/\(folder)/\(name)"
                if TrashPolicy.refusal(for: path, home: home) == nil, let item = await CleanupItem.measure(path), item.size > 0 {
                    result.append(item)
                }
            }
        }
        // Startup entries for a program that no longer exists, whoever made it.
        for name in names(in: "\(home)/Library/LaunchAgents") where name.hasSuffix(".plist") {
            let path = "\(home)/Library/LaunchAgents/\(name)"
            if let program = launchProgram(of: path), program.hasPrefix("/"), !program.hasPrefix("/Volumes/"),
               isMissing(program), TrashPolicy.refusal(for: path, home: home) == nil, let item = await CleanupItem.measure(path) {
                result.append(item)
            }
        }
        return result.sorted { $0.size > $1.size }
    }

    private static func launchProgram(of path: String) -> String? {
        guard let data = FileManager.default.contents(atPath: path),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        return plist["Program"] as? String ?? (plist["ProgramArguments"] as? [String])?.first
    }

    /// Only a definite "no such file" counts; a folder that can't be read proves nothing.
    private static func isMissing(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) != 0 && errno == ENOENT
    }

    private static func developer(of id: String) -> String? {
        let parts = id.lowercased().split(separator: ".")
        return parts.count >= 2 ? parts.prefix(2).joined(separator: ".") : nil
    }

    private static let domains: Set<String> = ["com", "org", "net", "io", "co", "de", "app", "dev", "me", "us", "uk", "fr", "ru", "jp", "ai", "tv", "eu", "ch", "nl", "se", "at", "it", "ca", "au", "edu", "pro", "xyz"]

    private static func isReverseDNS(_ id: String, parts count: Int) -> Bool {
        let parts = id.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= count, domains.contains(parts[0].lowercased()) || count == 2 else { return false }
        return parts.allSatisfy { !$0.isEmpty && $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" } }
    }

    private static func bundleID(of app: String) -> String? {
        // iPhone and iPad apps keep their real bundle inside a wrapper.
        for info in ["Contents/Info.plist", "WrappedBundle/Info.plist"] {
            if let data = FileManager.default.contents(atPath: app + "/" + info),
               let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
               let id = plist["CFBundleIdentifier"] as? String { return id }
        }
        return nil
    }

    private static func names(in folder: String) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
    }

    private static func isRealFolder(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }
}
