import Foundation
import Testing
@testable import DiskLensCore

extension Fixture {
    func path(_ relative: String) -> String { DiskScanner(path: root.path).tree.rootPath + "/" + relative }
    func copy(_ from: String, _ to: String) throws {
        let target = root.appending(path: to)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contentsOf: root.appending(path: from)).write(to: target)  // a real copy, not a clone
    }
    func age(_ path: String, days: Double) throws {
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -days * 86_400)], ofItemAtPath: root.path + "/" + path)
    }
}

@Test func duplicatesMatchByContentAndSkipPackages() async throws {
    let fixture = try Fixture()
    try fixture.write("a/photo.jpg", bytes: 300_000)
    try fixture.copy("a/photo.jpg", "b/other name.jpg")
    try fixture.copy("a/photo.jpg", "Pictures.photoslibrary/photo.jpg")
    try fixture.copy("a/photo.jpg", "Some.app/photo.jpg")
    try fixture.copy("a/photo.jpg", ".hidden/photo.jpg")
    try FileManager.default.linkItem(atPath: fixture.root.path + "/a/photo.jpg", toPath: fixture.root.path + "/a/hardlink.jpg")
    try fixture.age("b/other name.jpg", days: 5)
    // Same size and same ends, different middle: only a full comparison tells them apart.
    var bytes = try Data(contentsOf: fixture.root.appending(path: "a/photo.jpg"))
    bytes[150_000] ^= 0xFF
    try bytes.write(to: fixture.root.appending(path: "a/almost.jpg"))

    let groups = await DuplicateFinder.find(in: await fixture.scan(), minSize: 1000)
    #expect(groups.count == 1)
    let group = try #require(groups.first)
    #expect(group.files.count == 2)
    #expect(group.files.first?.item.name == "other name.jpg")  // oldest first
    #expect(group.recoverable == group.files[1].item.size)
}

@Test func clonesFreeNothing() async throws {
    let fixture = try Fixture()
    try fixture.write("one.bin", bytes: 300_000)
    try #require(clonefile(fixture.root.path + "/one.bin", fixture.root.path + "/two.bin", 0) == 0)
    try fixture.copy("one.bin", "real.bin")
    let group = try #require(await DuplicateFinder.find(in: await fixture.scan(), minSize: 1000).first)
    #expect(group.files.count == 3)
    #expect(group.freed(byRemoving: [fixture.path("two.bin")]) == 0)
    #expect(group.freed(byRemoving: [fixture.path("one.bin"), fixture.path("two.bin")]) == group.files[0].item.size)
}

@Test func neverRemovesTheLastGoodCopy() async throws {
    let fixture = try Fixture()
    try fixture.write("1.bin", bytes: 50_000)
    for name in ["2.bin", "3.bin"] { try fixture.copy("1.bin", name) }
    let groups = await DuplicateFinder.find(in: await fixture.scan(), minSize: 1000)
    let (one, two, three) = (fixture.path("1.bin"), fixture.path("2.bin"), fixture.path("3.bin"))
    #expect(DuplicateFinder.safeToRemove([one, two], from: groups) == [one, two])
    #expect(DuplicateFinder.safeToRemove([one, two, three], from: groups) == [])
    #expect(DuplicateFinder.safeToRemove([one, two, three], from: groups, allowingLast: true) == [one, two, three])
    // The copy being kept was edited afterward, so it no longer is a copy.
    try fixture.write("3.bin", bytes: 50_000)
    #expect(DuplicateFinder.safeToRemove([one, two], from: groups) == [])
    #expect(DuplicateFinder.safeToRemove([one, two], from: groups, allowingLast: true) == [])
    #expect(DuplicateFinder.safeToRemove([one, two, three], from: groups, allowingLast: true) == [one, two])
    #expect(DuplicateFinder.safeToRemove([one, three], from: groups) == [one])
}

@Test func projectsNeedARecipeAndIgnoreBuildActivity() async throws {
    let fixture = try Fixture()
    for path in ["web/package.json", "web/index.js", "web/node_modules/x/index.js", "web/node_modules/x/node_modules/y/a.js",
                 "rust/Cargo.toml", "rust/target/out", "photos/target/wedding.jpg", "photos/build/plan.txt", "gems/node_modules/z.js",
                 "rails/Gemfile.lock", "rails/vendor/bundle/gem.rb", "rails/vendor/own-code.rb",
                 "py/requirements.txt", "py/venv/pyvenv.cfg", "py/venv/lib.py"] { try fixture.write(path, bytes: 5_000) }
    for path in ["web/package.json", "web/index.js"] { try fixture.age(path, days: 200) }
    let projects = ProjectFinder.find(in: await fixture.scan())
    let found = Dictionary(uniqueKeysWithValues: projects.map { ($0.name, $0.items.map { String($0.path.dropFirst(fixture.path("").count)) }) })
    #expect(found == ["web": ["web/node_modules"], "rust": ["rust/target"], "rails": ["rails/vendor/bundle"], "py": ["py/venv"]])
    let web = try #require(projects.first { $0.name == "web" })
    #expect(web.lastActivity.timeIntervalSinceNow < -199 * 86_400)
}

@Test func oldFilesUseTheLatestSignOfUse() async throws {
    let fixture = try Fixture()
    try fixture.write("movie.mov", bytes: 200_000)
    try fixture.age("movie.mov", days: 900)
    try fixture.write("Library/cache.bin", bytes: 200_000)
    let files = OldFileFinder.find(in: await fixture.scan(), minSize: 100_000)
    #expect(files.map(\.item.name) == ["movie.mov"])
    // Changed long ago but added to this folder today.
    #expect(try #require(files.first).lastUsed.timeIntervalSinceNow > -3600)
}

@Test func uninstallerKeepsOtherAppsFiles() async throws {
    let fixture = try Fixture()
    func app(_ name: String, _ id: String) throws {
        let folder = fixture.root.appending(path: "Applications/\(name).app/Contents")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id], format: .xml, options: 0).write(to: folder.appending(path: "Info.plist"))
    }
    try app("Browser", "com.maker.Browser")
    try app("Browser Beta", "com.maker.Browser.beta")
    try app("Safari", "com.apple.Safari")
    for path in ["Caches/com.maker.Browser/a", "Caches/com.maker.Browser.beta/a", "Caches/com.maker.BrowserTools/a",
                 "Preferences/com.maker.Browser.plist", "Application Support/Browser/data", "Application Support/Unrelated/data",
                 "Group Containers/AB12.com.maker.Browser/a", "Caches/com.gone.Editor/a", "Preferences/com.gone.Editor.plist",
                 "Caches/com.maker.OldThing/a", "Caches/com.apple.thing.x/a", "Caches/com.known.Tool.x/a", "Caches/Plain Name/a"] {
        try fixture.write("Library/" + path, bytes: 5_000)
    }
    let home = fixture.root.path
    let apps = Uninstaller.installedApps(in: [home + "/Applications"])
    #expect(apps.map(\.name) == ["Browser", "Browser Beta"])

    let related = await Uninstaller.relatedItems(to: apps[0], among: apps, home: home)
    #expect(Set(related.filter(\.isCertain).map(\.item.name)) == ["com.maker.Browser", "com.maker.Browser.plist"])
    #expect(Set(related.filter { !$0.isCertain }.map(\.item.name)) == ["Browser", "AB12.com.maker.Browser"])

    let leftovers = await Uninstaller.leftovers(installed: apps, home: home, isKnown: { $0 == "com.known.Tool.x" })
    #expect(Set(leftovers.map(\.name)) == ["com.gone.Editor", "com.gone.Editor.plist"])
}

@Test func changesPointToTheDeepestFolderWithoutOverlap() {
    func snapshot(_ folders: [String: Int64]) -> Snapshot {
        Snapshot(root: "/r", date: .now, total: folders["/r"]!, unreadable: 0, folders: folders)
    }
    let mb: Int64 = 1_000_000
    let old = snapshot(["/r": 1000 * mb, "/r/a": 500 * mb, "/r/a/b": 400 * mb, "/r/gone": 100 * mb, "/r/same": 300 * mb])
    let new = snapshot(["/r": 1350 * mb, "/r/a": 900 * mb, "/r/a/b": 800 * mb, "/r/same": 300 * mb, "/r/new": 60 * mb])
    let changes = new.changes(since: old)
    #expect(changes.map(\.path) == ["/r/a/b", "/r/gone", "/r/new"])
    #expect(changes.map { $0.delta / mb } == [400, -100, 60])

    // Growth and shrinkage that cancel out are still reported.
    let x = snapshot(["/r": 500 * mb, "/r/a": 500 * mb, "/r/a/1": 400 * mb, "/r/a/2": 100 * mb])
    let y = snapshot(["/r": 500 * mb, "/r/a": 500 * mb, "/r/a/1": 100 * mb, "/r/a/2": 400 * mb])
    #expect(Set(y.changes(since: x).map(\.path)) == ["/r/a/1", "/r/a/2"])
}

@Test func snapshotsRoundTrip() async throws {
    let fixture = try Fixture()
    try fixture.write("data/big/blob", bytes: 6_000_000)
    let tree = await fixture.scan()
    let snapshot = Snapshot(tree: tree, unreadable: 0)
    #expect(Set(snapshot.folders.keys) == [tree.rootPath, tree.rootPath + "/data", tree.rootPath + "/data/big"])
    let store = SnapshotStore(directory: fixture.root.appending(path: "store"))
    for offset in 0..<23 {
        try store.save(Snapshot(root: snapshot.root, date: Date(timeIntervalSince1970: Double(1000 + offset)), total: 1, unreadable: 0, folders: snapshot.folders))
    }
    let loaded = store.load(root: snapshot.root)
    #expect(loaded.count == 20)
    #expect(loaded.first?.date == Date(timeIntervalSince1970: 1022))
    #expect(loaded.first?.folders == snapshot.folders)
    #expect(store.latest().count == 1)
}

@Test func lowSpaceAlertsOnceADay() {
    let now = Date()
    #expect(!LowSpacePolicy.shouldAlert(free: 50, threshold: 20, lastAlert: nil, now: now))
    #expect(LowSpacePolicy.shouldAlert(free: 10, threshold: 20, lastAlert: nil, now: now))
    #expect(!LowSpacePolicy.shouldAlert(free: 10, threshold: 20, lastAlert: now.addingTimeInterval(-3600), now: now))
    #expect(LowSpacePolicy.shouldAlert(free: 10, threshold: 20, lastAlert: now.addingTimeInterval(-90_000), now: now))
}
