import Foundation

/// One kind of trace that a browser or macOS keeps about what you did.
public struct PrivacyTrace: Identifiable, Sendable {
    public enum Action: Sendable { case trash, resetRecents, resetPreviews }
    public let id: String
    public let group: String
    public let title: String
    public let detail: String
    public let symbol: String
    public let paths: [String]
    public let size: Int64
    /// The app that must be closed first, because it keeps these files open.
    public let appID: String?
    public let action: Action
}

public enum PrivacyFinder {
    struct Browser { let name, appID, folder: String }

    static let chromium = [
        Browser(name: "Google Chrome", appID: "com.google.Chrome", folder: "Google/Chrome"),
        Browser(name: "Arc", appID: "company.thebrowser.Browser", folder: "Arc/User Data"),
        Browser(name: "Microsoft Edge", appID: "com.microsoft.edgemac", folder: "Microsoft Edge"),
        Browser(name: "Brave", appID: "com.brave.Browser", folder: "BraveSoftware/Brave-Browser"),
        Browser(name: "Vivaldi", appID: "com.vivaldi.Vivaldi", folder: "Vivaldi"),
        Browser(name: "Chromium", appID: "org.chromium.Chromium", folder: "Chromium"),
    ]

    /// Saved passwords, bookmarks, autofill and extensions are in other files, which are never listed.
    public static func find(home: String = NSHomeDirectory()) async -> [PrivacyTrace] {
        let support = home + "/Library/Application Support/"
        var result: [PrivacyTrace] = []

        func add(_ group: String, _ title: String, _ detail: String, _ symbol: String, _ paths: [String],
                 appID: String? = nil, action: PrivacyTrace.Action = .trash) async {
            var found: [String] = [], size: Int64 = 0
            for path in paths {
                guard TrashPolicy.refusal(for: path, home: home) == nil, let item = await CleanupItem.measure(path) else { continue }
                found.append(path)
                size += item.size
            }
            guard !found.isEmpty else { return }
            result.append(PrivacyTrace(id: "\(group) · \(title)".replacingOccurrences(of: "/", with: "-"), group: group, title: title,
                                       detail: detail, symbol: symbol, paths: found, size: size, appID: appID, action: action))
        }
        func database(_ path: String) -> [String] { [path, path + "-journal", path + "-wal", path + "-shm"] }

        let cookies = "Signs you out of websites.", tabs = "Tabs and windows the browser would reopen. Open tabs are lost."
        let siteData = "Offline data and settings kept by websites. Unsynced work in web apps is lost, and some extensions may reset."

        for browser in chromium {
            let base = support + browser.folder
            let profiles = names(in: base).filter { FileManager.default.fileExists(atPath: "\(base)/\($0)/Preferences") && $0 != "System Profile" }.sorted()
            for profile in profiles {
                let folder = "\(base)/\(profile)/"
                let group = profiles.count == 1 ? browser.name : "\(browser.name) – \(profileName(folder) ?? profile) (\(profile))"
                let id = browser.appID
                await add(group, "Browsing history", "Visited pages, download list, top sites and address bar suggestions.", "clock.arrow.circlepath",
                          ["History", "Top Sites", "Shortcuts", "Network Action Predictor", "Favicons", "HistoryEmbeddings", "Media History", "DIPS"]
                              .flatMap { database(folder + $0) } + [folder + "Visited Links"], appID: id)
                await add(group, "Cookies", cookies, "person.badge.key",
                          database(folder + "Cookies") + database(folder + "Network/Cookies"), appID: id)
                // Extensions keep their own databases beside those of websites.
                let databases = names(in: folder + "IndexedDB").filter { !$0.hasPrefix("chrome-extension_") }.map { folder + "IndexedDB/" + $0 }
                await add(group, "Website data", siteData, "externaldrive.connected.to.line.below",
                          ["Local Storage", "Session Storage", "Service Worker", "File System"].map { folder + $0 } + databases, appID: id)
                await add(group, "Saved tabs", tabs, "macwindow.on.rectangle", ["Sessions", "Sessions_Encrypted"].map { folder + $0 }, appID: id)
            }
        }

        let firefox = support + "Firefox/Profiles"
        let profiles = names(in: firefox).filter { FileManager.default.fileExists(atPath: "\(firefox)/\($0)/prefs.js") }.sorted()
        for profile in profiles {
            let folder = "\(firefox)/\(profile)/"
            let group = profiles.count == 1 ? "Firefox" : "Firefox – \(profile.drop { $0 != "." }.dropFirst())"
            let id = "org.mozilla.firefox"
            await add(group, "Cookies", cookies, "person.badge.key", database(folder + "cookies.sqlite"), appID: id)
            let sites = names(in: folder + "storage/default").filter { !$0.hasPrefix("moz-extension") }.map { folder + "storage/default/" + $0 }
            await add(group, "Website data", siteData, "externaldrive.connected.to.line.below", sites + database(folder + "webappsstore.sqlite"), appID: id)
            await add(group, "Saved tabs", tabs, "macwindow.on.rectangle",
                      [folder + "sessionstore.jsonlz4", folder + "sessionstore-backups"], appID: id)
        }

        let mac = "This Mac", lists = support + "com.apple.sharedfilelist"
        let prefix = "com.apple.LSSharedFileList."
        let recents = names(in: lists).filter { $0.hasPrefix(prefix + "Recent") && $0.contains(".sfl") }.map { lists + "/" + $0 }
        let perApp = "\(lists)/\(prefix)ApplicationRecentDocuments"
        await add(mac, "Recent items", "Recent files, apps and servers in the Apple menu and in apps' Open Recent menus.", "clock",
                  recents + names(in: perApp).filter { $0.contains(".sfl") }.map { perApp + "/" + $0 }, action: .resetRecents)
        await add(mac, "Download log", "macOS's record of files you downloaded and where they came from. The files stay.", "arrow.down.circle",
                  database(home + "/Library/Preferences/com.apple.LaunchServices.QuarantineEventsV2"))
        await add(mac, "Terminal history", "Commands you typed, in all shells and tools. Close Terminal windows first or they may write it back.", "terminal",
                  [".zsh_history", ".zsh_sessions", ".bash_history", ".bash_sessions", ".python_history", ".node_repl_history", ".irb_history",
                   ".irb-history", ".psql_history", ".mysql_history", ".sqlite_history", ".lesshst", ".viminfo"].map { home + "/" + $0 })
        result.append(PrivacyTrace(id: "\(mac) · Saved file previews", group: mac, title: "Saved file previews",
                                   detail: "Thumbnails that can outlive the files they show. Cleared right away, not through the Trash.",
                                   symbol: "photo.on.rectangle", paths: [], size: 0, appID: nil, action: .resetPreviews))
        return result
    }

    private static func names(in folder: String) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
    }

    private static func profileName(_ folder: String) -> String? {
        guard let data = FileManager.default.contents(atPath: folder + "Preferences"),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return (json["profile"] as? [String: Any])?["name"] as? String
    }
}
