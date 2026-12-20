import Foundation
import Testing
@testable import DiskLensCore

@Test func topLevelDropsNestedItems() async throws {
    let fixture = try Fixture()
    try fixture.write("a/b/one.bin", bytes: 20_000)
    try fixture.write("c/two.bin", bytes: 5_000)
    let tree = await fixture.scan()
    let one = try #require(tree.search("one.bin").first).id
    let two = try #require(tree.search("two.bin").first).id
    let lineage = tree.lineage(of: one)  // one, b, a, root
    #expect(tree.topLevel([one, lineage[1], lineage[2], two]) == [lineage[2], two])
    #expect(tree.topLevel([]) == [])
}

@Test func cleanupFindsClutterAndLeavesUserDataAlone() async throws {
    let fixture = try Fixture()
    let home = fixture.root.appending(path: "home").path
    let old = Date(timeIntervalSinceNow: -100 * 86_400)
    for path in ["Library/Caches/com.example.app/blob", "Library/Caches/com.apple.Safari/blob",
                 "Library/Caches/JetBrains/Ruby/LocalHistory/changes", "Library/Logs/App/app.log",
                 "Library/Logs/DiagnosticReports/crash.ips", ".npm/_cacache/x", "Downloads/Setup.DMG",
                 "Downloads/thesis.pdf", "outside/precious"] {
        try fixture.write("home/" + path, bytes: 5_000)
    }
    // Linked folders must not be followed.
    try FileManager.default.createDirectory(atPath: home + "/Library/Developer/Xcode", withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(atPath: home + "/Library/Developer/Xcode/DerivedData", withDestinationPath: home + "/outside")
    try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: home + "/Library/Caches/com.example.app")

    let rules = CleanupRule.standard(home: home, library: fixture.root.path + "/none")
    let groups = await CleanupFinder.find(rules, home: home)
    let found = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0.items.map(\.name).sorted()) })
    #expect(found["caches"] == ["com.example.app"])
    #expect(found["logs"] == ["App", "crash.ips"])
    #expect(found["xcode"] == [])
    #expect(found["developer"] == ["_cacache"])
    #expect(found["installers"] == ["Setup.DMG"])
    // The folder looks old, but a file inside it is new.
    let cache = try #require(groups.first { $0.id == "caches" }?.items.first)
    #expect(cache.lastChanged.timeIntervalSinceNow > -3600)
}

@Test func wiperFillsToTheReserveAndLeavesNothingBehind() async throws {
    let fixture = try Fixture()
    var info = statfs()
    statfs(fixture.root.path, &info)
    let free = Int64(info.f_bavail) * Int64(info.f_bsize)
    // Both limits are explicit: this runs on a real disk and must never fill it.
    let wiper = FreeSpaceWiper(directory: fixture.root.path, reserve: free - 40_000_000, finalReserve: free - 60_000_000)
    #expect(try await wiper.run() == .finished)
    #expect(wiper.progress.written < 1_000_000_000)
    #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.root.path).isEmpty)
}

@Test func wiperCanBeCancelledAndReportsErrors() async throws {
    let fixture = try Fixture()
    let wiper = FreeSpaceWiper(directory: fixture.root.path, reserve: .max, finalReserve: .max)
    wiper.cancel()
    #expect(try await wiper.run() == .cancelled)
    #expect(wiper.progress.written == 0)
    await #expect(throws: POSIXError.self) {
        try await FreeSpaceWiper(directory: "/nonexistent", reserve: .max, finalReserve: .max).run()
    }
}

@Test func emptyingTheTrashDeletesOnlyWhatWasListed() async throws {
    let fixture = try Fixture()
    func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: fixture.root.path + "/" + path) }
    try fixture.write("home/.Trash/folder/a.bin", bytes: 20_000)
    try fixture.write("home/.Trash/b.bin", bytes: 5_000)
    try fixture.write("home/precious/photo.jpg", bytes: 5_000)
    // A link in the Trash: only the link may go, never what it points to.
    try FileManager.default.createSymbolicLink(atPath: fixture.root.path + "/home/.Trash/link", withDestinationPath: fixture.root.path + "/home/precious")

    let bin = TrashBin.standard(volumes: ["/"], home: fixture.root.path + "/home")
    let contents = await bin.contents()
    #expect(contents.items.map(\.name) == ["folder", "b.bin", "link"])
    try fixture.write("home/.Trash/late.bin", bytes: 10)

    let outsider = CleanupItem(path: fixture.root.path + "/home/precious", size: 1, fileCount: 1, lastChanged: .now)
    let sneaky = CleanupItem(path: fixture.root.path + "/home/.Trash/..", size: 1, fileCount: 1, lastChanged: .now)
    let outcome = bin.delete(contents.items + [outsider, sneaky])
    #expect(outcome.deleted == 3)
    #expect(outcome.failures.count == 2)
    #expect(outcome.freed == contents.size)
    #expect(exists("home/precious/photo.jpg"))
    #expect(exists("home/.Trash/late.bin"))
    #expect(!exists("home/.Trash/folder"))
}

@Test func trashReportsWhenItIsBlockedOrLinked() async throws {
    let fixture = try Fixture()
    try fixture.write("home/.Trash/a", bytes: 10)
    try fixture.write("elsewhere/a", bytes: 10)
    let trash = fixture.root.path + "/home/.Trash"
    chmod(trash, 0)
    #expect(await TrashBin(folders: [trash]).contents().isBlocked)
    chmod(trash, 0o755)

    let link = fixture.root.path + "/linked"
    try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: fixture.root.path + "/elsewhere")
    let linked = TrashBin(folders: [link])
    #expect(await linked.contents().items.isEmpty)
    #expect(linked.delete([CleanupItem(path: link + "/a", size: 1, fileCount: 1, lastChanged: .now)]).deleted == 0)
}
