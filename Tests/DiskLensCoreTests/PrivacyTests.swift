import Foundation
import Testing
@testable import DiskLensCore

private extension Fixture {
    func text(_ path: String, _ content: String) throws {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: url)
    }
    func plist(_ path: String, _ value: [String: Any]) throws {
        try text(path, "")
        try PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0).write(to: root.appending(path: path))
    }
    var home: String { path("x").replacingOccurrences(of: "/x", with: "", options: [.anchored, .backwards]) }
}

@Test func protectedPathsCoverInsideOutsideAndLinks() throws {
    let fixture = try Fixture()
    try fixture.text("Keep/inner/a.txt", "a")
    try fixture.text("Keepsake/b.txt", "b")
    try FileManager.default.createSymbolicLink(atPath: fixture.path("alias"), withDestinationPath: fixture.path("Keep"))
    let list = ProtectedPaths()
    #expect(!list.covers(fixture.path("Keep")))
    list.set([fixture.path("Keep")])
    #expect(list.covers(fixture.path("Keep")))
    #expect(list.covers(fixture.path("keep/INNER/a.txt")))
    #expect(list.covers(fixture.path("alias/inner/a.txt")))  // the same file through a link
    #expect(list.covers(fixture.root.path))                  // would take Keep with it
    #expect(list.covers("/"))
    #expect(!list.covers(fixture.path("alias")))             // only the link itself
    #expect(!list.covers(fixture.path("Keepsake/b.txt")))
}

@Test func trashPolicyRefusesProtectedItems() throws {
    let fixture = try Fixture()
    try fixture.text("Keep/a.txt", "a")
    ProtectedPaths.shared.set([fixture.path("Keep")])
    defer { ProtectedPaths.shared.set([]) }
    #expect(TrashPolicy.refusal(for: fixture.path("Keep/a.txt")) != nil)
    #expect(TrashPolicy.refusal(for: fixture.path("other")) == nil)
}

@Test func privacyNeverListsPasswordsBookmarksOrExtensions() async throws {
    let fixture = try Fixture()
    let chrome = "Library/Application Support/Google/Chrome/Default/"
    for name in ["History", "History-journal", "Cookies", "Login Data", "Login Data For Account", "Web Data", "Bookmarks", "Extension Cookies",
                 "Extensions/x/a.js", "Local Extension Settings/x/1", "IndexedDB/chrome-extension_abc/1", "IndexedDB/https_site.com_0/1",
                 "Local Storage/leveldb/1", "Sessions/Tabs_1"] { try fixture.text(chrome + name, "data") }
    try fixture.text(chrome + "Preferences", #"{"profile":{"name":"Work"}}"#)
    let firefox = "Library/Application Support/Firefox/Profiles/abc.default/"
    for name in ["prefs.js", "places.sqlite", "cookies.sqlite", "logins.json", "key4.db"] { try fixture.text(firefox + name, "data") }
    for name in ["RecentDocuments.sfl3", "FavoriteItems.sfl3", "ApplicationRecentDocuments/com.x.sfl3"] {
        try fixture.text("Library/Application Support/com.apple.sharedfilelist/com.apple.LSSharedFileList." + name, "data")
    }
    try fixture.text(".zsh_history", "ls")

    let traces = await PrivacyFinder.find(home: fixture.home)
    let paths = traces.flatMap(\.paths)
    for banned in ["Login Data", "Web Data", "Bookmarks", "Extension", "extension_", "places.sqlite", "logins.json", "key4.db", "Favorite", "prefs.js", "Preferences"] {
        #expect(!paths.contains { $0.contains(banned) }, "\(banned)")
    }
    for wanted in ["Default/History", "History-journal", "Default/Cookies", "https_site.com_0", "Local Storage", "Sessions", "cookies.sqlite",
                   "RecentDocuments.sfl3", "com.x.sfl3", ".zsh_history"] {
        #expect(paths.contains { $0.hasSuffix(wanted) }, "\(wanted)")
    }
    #expect(Set(traces.map(\.id)).count == traces.count)
    #expect(traces.first { $0.title == "Cookies" }?.appID == "com.google.Chrome")
}

@Test func sensitiveFilesAreFoundWithoutCommonFalseAlarms() async throws {
    let fixture = try Fixture()
    let pem = "-----BEGIN RSA PRIVATE KEY-----\nabc"
    let expected: [String: SensitiveFile.Kind] = [
        "Desktop/My Passwords.txt": .passwords, "Downloads/export.csv": .passwords, "Documents/github-recovery-codes.txt": .passwords,
        "Documents/server.pem": .keys, "code/app/.env": .keys, "notes/aws.txt": .keys, "Documents/id_rsa": .keys,
        "Pictures/passport scan.jpg": .identity, "Documents/Driver's License.pdf": .identity, "Documents/form.txt": .identity,
        "Documents/2023 W-2.pdf": .financial, "Documents/1099-INT.pdf": .financial, "Documents/me.tax2022": .financial,
    ]
    for name in expected.keys { try fixture.text(name, "content") }
    try fixture.text("Downloads/export.csv", "name,url,username,password\nx,y,z,w")
    try fixture.text("Documents/server.pem", pem)
    try fixture.text("Documents/id_rsa", pem)
    try fixture.text("code/app/.env", "DEBUG=1\nAPI_KEY=abcdef123456789")
    try fixture.text("notes/aws.txt", "key AKIAABCDEFGHIJKLMNOP")
    try fixture.text("Documents/form.txt", "SSN: 123-45-6789")
    // None of these should be listed.
    try fixture.text("Documents/cert.pem", "-----BEGIN CERTIFICATE-----")
    try fixture.text("Documents/Slides.key", "keynote")
    try fixture.text("Pictures/DSC 1099.jpg", "photo")
    try fixture.text("code/app/.env.example", "API_KEY=abcdef123456789")
    try fixture.text("code/other/.env", "API_KEY=\nDEBUG=true")
    try fixture.text("code/app/node_modules/x/key.pem", pem)
    try fixture.text("Documents/phone.txt", "555-123-4567 and 2024-10-12 and 123-45-67890")
    try fixture.text("Documents/data.csv", "name,total\na,1")
    try fixture.text(".zsh_history", "ls\nmysql --password=hunter2 db\nexport GITHUB_TOKEN=abcd1234efgh\necho $API_KEY\n")

    let found = SensitiveFinder.find(in: await fixture.scan(), home: fixture.home)
    let kinds = Dictionary(uniqueKeysWithValues: found.map { (String($0.id.dropFirst(fixture.home.count + 1)), $0.kind) })
    #expect(kinds.filter { $0.key != ".zsh_history" } == expected)
    let history = try #require(found.first { $0.id.hasSuffix(".zsh_history") })
    #expect(history.reason.hasPrefix("2 commands"))
    #expect(!found.contains { $0.reason.contains("hunter2") })
}

@Test func staleDataIsSortedIntoGroupsOnce() async throws {
    let fixture = try Fixture()
    try fixture.write("Downloads/App.dmg", bytes: 5000)
    try fixture.write("Downloads/Screenshot 2023-01-01 at 10.00.00.png", bytes: 5000)
    try fixture.write("Downloads/folder/report.pdf", bytes: 5000)
    try fixture.write("Desktop/Screenshot 2023-01-02 at 10.00.00.png", bytes: 5000)
    try fixture.write("Desktop/work.png", bytes: 5000)
    try fixture.write("Library/Messages/Attachments/ab/01/GUID/movie.mov", bytes: 1_200_000)
    try fixture.write("Library/Messages/Attachments/ab/01/GUID/small.jpg", bytes: 5000)
    let backup = "Library/Application Support/MobileSync/Backup/0000-ABC/"
    try fixture.write(backup + "Manifest.db", bytes: 5000)
    let date = Date(timeIntervalSince1970: 1_600_000_000)
    try fixture.plist(backup + "Info.plist", ["Device Name": "Test iPhone", "Last Backup Date": date])

    let groups = await StaleFinder.find(home: fixture.home)
    func names(_ kind: StaleGroup.Kind) -> Set<String> { Set(groups.first { $0.kind == kind }?.items.map(\.title) ?? []) }
    #expect(names(.installers) == ["App.dmg"])
    #expect(names(.downloads) == ["folder"])
    #expect(names(.screenshots).count == 2)
    #expect(names(.messages) == ["movie.mov"])
    #expect(names(.backups) == ["Test iPhone"])
    #expect(groups.first { $0.kind == .backups }?.items.first?.lastUsed == date)
    let ids = groups.flatMap(\.items).map(\.id)
    #expect(Set(ids).count == ids.count)
}

@Test func startupEntriesCountAsLeftoversOnlyWhenTheirProgramIsGone() async throws {
    let fixture = try Fixture()
    try fixture.plist("Library/LaunchAgents/dead.plist", ["Label": "dead", "ProgramArguments": [fixture.path("gone/tool"), "-x"]])
    try fixture.plist("Library/LaunchAgents/alive.plist", ["Label": "alive", "ProgramArguments": ["/bin/sh", "-c", "x"]])
    try fixture.plist("Library/LaunchAgents/relative.plist", ["Label": "r", "ProgramArguments": ["tool"]])
    try fixture.plist("Library/LaunchAgents/disk.plist", ["Label": "d", "Program": "/Volumes/Unplugged/tool"])
    let names = await Uninstaller.leftovers(installed: [], home: fixture.home).map(\.name)
    #expect(names == ["dead.plist"])
}
