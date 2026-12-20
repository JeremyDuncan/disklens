import CoreGraphics
import Foundation
import Testing
@testable import DiskLensCore

/// A throwaway folder that is deleted with the test.
final class Fixture {
    let root: URL
    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "disklens-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: root) }

    func write(_ path: String, bytes: Int) throws {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((0..<bytes).map { _ in UInt8.random(in: 0...255) }).write(to: url)
    }
    func scan() async -> FileTree {
        let scanner = DiskScanner(path: root.path)
        #expect(await scanner.run())
        return scanner.tree
    }
}

/// Allocated bytes of regular files according to `du`, excluding folders themselves.
func du(_ url: URL) throws -> Int64 {
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(filePath: "/usr/bin/du")
    process.arguments = ["-sk", url.path]
    process.standardOutput = pipe
    try process.run()
    let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    return Int64(text.split(separator: "\t")[0])! * 1024
}

@Test func totalsMatchDu() async throws {
    let fixture = try Fixture()
    for index in 0..<300 { try fixture.write("d\(index % 7)/e\(index % 3)/f\(index).bin", bytes: index * 100 + 1) }
    let tree = await fixture.scan()
    #expect(tree.entry(FileTree.root).fileCount == 300)
    #expect(tree.entry(FileTree.root).size == (try du(fixture.root)))
}

@Test func hardLinksCountOnceAndSymlinksAreNotFollowed() async throws {
    let fixture = try Fixture()
    try fixture.write("a/original.mov", bytes: 100_000)
    try FileManager.default.linkItem(at: fixture.root.appending(path: "a/original.mov"), to: fixture.root.appending(path: "copy.mov"))
    try FileManager.default.createSymbolicLink(at: fixture.root.appending(path: "loop"), withDestinationURL: fixture.root)
    let tree = await fixture.scan()
    #expect(tree.entry(FileTree.root).fileCount == 3)
    #expect(tree.entry(FileTree.root).size == (try du(fixture.root)))
}

@Test func unreadableFoldersAreReported() async throws {
    let fixture = try Fixture()
    try fixture.write("locked/secret.txt", bytes: 10)
    let locked = fixture.root.appending(path: "locked").path
    chmod(locked, 0)
    defer { chmod(locked, 0o755) }
    let scanner = DiskScanner(path: fixture.root.path)
    _ = await scanner.run()
    #expect(scanner.progress.unreadable == 1)
    #expect(scanner.tree.children(of: FileTree.root).entries.first?.isUnreadable == true)
}

@Test func pathsSearchSummaryAndRemoval() async throws {
    let fixture = try Fixture()
    try fixture.write("movies/Été Holiday.MP4", bytes: 50_000)
    try fixture.write("src/main.swift", bytes: 5_000)
    try fixture.write("Thing.app/Contents/MacOS/Thing", bytes: 9_000)
    let tree = await fixture.scan()

    let hit = try #require(tree.search("holiday").first)
    #expect(FileManager.default.fileExists(atPath: tree.path(of: hit.id)))
    #expect(hit.category == .video)

    let summary = tree.summarize(FileTree.root)
    #expect(summary.categories.map(\.category) == [.video, .app, .code])
    #expect(summary.extensions.first?.label == ".mp4")
    #expect(summary.largest.first?.id == hit.id)
    #expect(tree.summarize(FileTree.root, largestIn: .code).largest.map(\.name) == ["main.swift"])

    let before = tree.entry(FileTree.root)
    let folder = tree.lineage(of: hit.id)[1]
    tree.remove(folder)
    tree.remove(folder)
    #expect(tree.entry(FileTree.root).size == before.size - hit.size)
    #expect(tree.entry(FileTree.root).fileCount == 2)
    #expect(tree.search("holiday").isEmpty)
}

@Test func cancelStopsTheScan() async throws {
    let fixture = try Fixture()
    try fixture.write("a/b", bytes: 1)
    let scanner = DiskScanner(path: fixture.root.path)
    scanner.cancel()
    #expect(await scanner.run() == false)
}

@Test func squarifyPreservesAreaWithoutOverlap() {
    let rect = CGRect(x: 10, y: 20, width: 600, height: 400)
    let weights: [CGFloat] = [60, 60, 40, 30, 20, 20, 10, 5, 1, 0.5]
    let areas = weights.map { $0 * 240_000 / weights.reduce(0, +) }
    let cells = Treemap.squarify(areas, in: rect)
    #expect(cells.count == areas.count)
    for (cell, area) in zip(cells, areas) {
        #expect(abs(cell.width * cell.height - area) < 0.01)
        #expect(rect.insetBy(dx: -0.01, dy: -0.01).contains(cell))
    }
    for a in cells.indices {
        for b in cells.indices where b > a {
            let overlap = cells[a].intersection(cells[b])
            #expect(overlap.isNull || overlap.width * overlap.height < 0.01)
        }
    }
}

@Test func layoutCellsStayInsideTheView() async throws {
    let fixture = try Fixture()
    for index in 0..<60 { try fixture.write("a\(index % 4)/b/c\(index % 5)/f\(index).jpg", bytes: index * 900 + 1) }
    let tree = await fixture.scan()
    let cells = Treemap.layout(tree, root: FileTree.root, in: CGSize(width: 900, height: 600))
    #expect(cells.contains { $0.kind == .file })
    #expect(cells.contains { $0.kind == .folder })
    #expect(cells.allSatisfy { CGRect(x: -0.01, y: -0.01, width: 900.02, height: 600.02).contains($0.rect) })
}

@Test func blocksStandForTheOutermostFolder() async throws {
    let fixture = try Fixture()
    try fixture.write("Foo.app/Contents/a.bin", bytes: 50_000)
    try fixture.write("Foo.app/Contents/b.bin", bytes: 50_000)
    let tree = await fixture.scan()
    let block = try #require(Treemap.layout(tree, root: FileTree.root, in: CGSize(width: 900, height: 600)).first)
    #expect(block.label == "Foo.app / Contents")
    #expect(tree.entry(block.node).name == "Foo.app")
}

@Test func extensions() {
    func pack(_ name: String) -> String {
        Array(name.utf8).withUnsafeBufferPointer { PackedExtension(fileName: $0).text }
    }
    #expect(pack("Movie.MP4") == "mp4")
    #expect(pack("archive.tar.gz") == "gz")
    #expect(pack(".gitignore") == "")
    #expect(pack("README") == "")
    #expect(pack("a.averylongextension") == "")
    #expect(pack("a.12345678") == "12345678")
}

@Test func trashPolicy() {
    let home = "/Users/me"
    for path in ["/", "/System/Library/x", "/usr/bin/x", "/Users/me", "/Users/you", "/Users/me/Library",
                 "/Users/me/Documents", "/Applications", "/Volumes/Disk", "/Users/me/.Trash/old"] {
        #expect(TrashPolicy.refusal(for: path, home: home) != nil, "\(path)")
    }
    for path in ["/Users/me/Documents/a.pdf", "/Applications/Foo.app", "/usr/local/Cellar/x",
                 "/Users/me/Library/Caches/foo", "/Volumes/Disk/folder", "/Systematic"] {
        #expect(TrashPolicy.refusal(for: path, home: home) == nil, "\(path)")
    }
}
