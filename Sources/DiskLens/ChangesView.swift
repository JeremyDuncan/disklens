import DiskLensCore
import SwiftUI

@MainActor @Observable
final class ChangesModel {
    private let store = SnapshotStore()
    private(set) var roots: [String] = []
    private(set) var snapshots: [Snapshot] = []
    private(set) var changes: [Snapshot.Change] = []
    private(set) var isLoaded = false
    var root: String? { didSet { if oldValue != root { Task { await load() } } } }
    var baseline: Date? { didSet { if oldValue != baseline { Task { await compare() } } } }

    var current: Snapshot? { snapshots.first }
    var previous: Snapshot? { snapshots.dropFirst().first { $0.date == baseline } }

    func record(_ tree: FileTree, unreadable: Int) async {
        let store = store
        await Task.detached(priority: .utility) { try? store.save(Snapshot(tree: tree, unreadable: unreadable)) }.value
        root = tree.rootPath
        await load()
    }

    func load() async {
        let store = store
        let found = await Task.detached { store.latest().map(\.root) }.value
        roots = found
        guard let root = root ?? found.first else {
            (snapshots, changes, isLoaded) = ([], [], true)
            return
        }
        if self.root != root { self.root = root }
        let loaded = await Task.detached { store.load(root: root) }.value
        guard self.root == root else { return }
        snapshots = loaded
        if !snapshots.dropFirst().contains(where: { $0.date == baseline }) { baseline = snapshots.dropFirst().first?.date }
        await compare()
        isLoaded = true
    }

    private func compare() async {
        guard let current, let previous else {
            changes = []
            return
        }
        let result = await Task.detached(priority: .userInitiated) { current.changes(since: previous) }.value
        if self.previous?.date == previous.date { changes = result }
    }

    func deleteHistory() async {
        try? store.deleteAll()
        (root, baseline) = (nil, nil)
        await load()
    }
}

struct ChangesView: View {
    @Environment(AppModel.self) private var app
    @Environment(ChangesModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("What Changed").font(.title2.weight(.semibold))
                    Text("Compares your latest scan with an earlier one.").foregroundStyle(.secondary)
                }
                Spacer()
                if model.roots.count > 1 {
                    Picker("Location", selection: $model.root) {
                        ForEach(model.roots, id: \.self) { Text(name($0)).tag(Optional($0)) }
                    }
                    .fixedSize()
                }
                if model.snapshots.count > 1 {
                    Picker("Since", selection: $model.baseline) {
                        ForEach(model.snapshots.dropFirst()) { Text($0.date.formatted(date: .abbreviated, time: .shortened)).tag(Optional($0.date)) }
                    }
                    .fixedSize()
                }
                if let root = model.root {
                    Button("Scan Now") { app.scan(URL(filePath: root)) }.disabled(app.phase == .scanning)
                }
                Menu("More", systemImage: "ellipsis") {
                    Button("Delete Scan History", role: .destructive) { Task { await model.deleteHistory() } }
                }
                .labelStyle(.iconOnly).menuIndicator(.hidden).fixedSize()
            }
            .padding(16)
            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task { await model.load() }
    }

    private func name(_ root: String) -> String {
        root == "/" ? app.volumes.first { $0.url.path == "/" }?.name ?? "/" : (root as NSString).lastPathComponent
    }

    @ViewBuilder private var content: some View {
        if !model.isLoaded {
            ProgressView()
        } else if let current = model.current, let previous = model.previous {
            VStack(alignment: .leading, spacing: 0) {
                let delta = current.total - previous.total
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(signed(delta)).font(.title.weight(.semibold))
                    Text("in \(name(current.root)) since \(previous.date.formatted(date: .abbreviated, time: .shortened)) · now \(formatBytes(current.total))")
                        .foregroundStyle(.secondary)
                }
                .padding(16)
                if abs(current.unreadable - previous.unreadable) > 20 {
                    Label("DiskLens could read a different set of folders in these scans, so some changes may not be real.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange).padding(.horizontal, 16).padding(.bottom, 10)
                }
                if model.changes.isEmpty {
                    ContentUnavailableView("No folder changed by more than 20 MB", systemImage: "equal.circle")
                } else {
                    let largest = model.changes.map { abs($0.delta) }.max() ?? 1
                    List(model.changes.prefix(300)) { change in ChangeRow(change: change, largest: largest, amount: signed(change.delta)) }
                }
            }
        } else {
            ContentUnavailableView {
                Label(model.current == nil ? "No scans yet" : "One more scan to go", systemImage: "clock.arrow.circlepath")
            } description: {
                Text(model.current == nil ? "DiskLens remembers folder sizes each time a scan finishes. Scan your disk now, then again in a few days."
                     : "The first scan is saved. Scan the same place again later to see what grew.")
            } actions: {
                if model.current == nil, let volume = app.volumes.first { Button("Scan \(volume.name)") { app.scan(volume.url) } }
            }
        }
    }

    private func signed(_ bytes: Int64) -> String { (bytes > 0 ? "+" : bytes < 0 ? "−" : "") + formatBytes(abs(bytes)) }
}

private struct ChangeRow: View {
    let change: Snapshot.Change
    let largest: Int64
    let amount: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: change.delta > 0 ? "arrow.up" : "arrow.down").foregroundStyle(.secondary).frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text((change.path as NSString).lastPathComponent).lineLimit(1).truncationMode(.middle)
                Text(change.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            // Growth extends right of the center line, shrinkage left.
            GeometryReader { geometry in
                let half = geometry.size.width / 2
                let width = max(2, half * Double(abs(change.delta)) / Double(largest))
                Rectangle().fill(.quaternary).frame(width: 1).offset(x: half)
                RoundedRectangle(cornerRadius: 2).fill(Theme.color(change.delta > 0 ? .system : .video))
                    .frame(width: width, height: 10).offset(x: change.delta > 0 ? half : half - width, y: geometry.size.height / 2 - 5)
            }
            .frame(width: 180, height: 22)
            Text(amount).monospacedDigit().frame(width: 90, alignment: .trailing)
        }
        .help(change.path)
        .contextMenu {
            if FileManager.default.fileExists(atPath: change.path) {
                Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: change.path)]) }
            }
        }
    }
}
