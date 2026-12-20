import AppKit
import DiskLensCore
import SwiftUI

@MainActor @Observable
final class AppsModel {
    private(set) var apps: [InstalledApp]?
    private(set) var sizes: [String: Int64] = [:]
    private(set) var current: InstalledApp?
    private(set) var appItem: CleanupItem?
    private(set) var related: [RelatedItem]?
    var search = ""
    var selected: Set<String> = []

    func load() async {
        guard apps == nil else { return }
        let found = await Task.detached(priority: .userInitiated) { Uninstaller.installedApps() }.value
        apps = found
        for app in found {
            sizes[app.path] = await Task.detached(priority: .utility) { () -> Int64 in
                let scanner = DiskScanner(path: app.path)
                _ = await scanner.run()
                return scanner.tree.entry(FileTree.root).size
            }.value
        }
    }

    func refresh() async {
        (apps, sizes) = (nil, [:])
        choose(nil)
        await load()
    }

    func choose(_ app: InstalledApp?) {
        (current, appItem, related, selected) = (app, nil, nil, [])
        guard let app else { return }
        let apps = apps ?? []
        Task {
            let items = await Task.detached(priority: .userInitiated) { await Uninstaller.relatedItems(to: app, among: apps) }.value
            guard current == app else { return }
            appItem = CleanupItem(path: app.path, size: sizes[app.path] ?? 0, fileCount: 1, lastChanged: .now)
            related = items
            selected = Set([app.path] + items.filter(\.isCertain).map(\.id))
        }
    }

    static func isRunning(_ app: InstalledApp) -> Bool {
        NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == app.bundleID }
    }

    func remove(_ items: [CleanupItem]) async -> Trash.Result {
        if let current, Self.isRunning(current) {
            return Trash.Result(failures: [(current.name, "Quit the app first, then try again.")])
        }
        var paths = items.map(\.path)
        var result = Trash.Result()
        // The app goes first: if it can't be removed, its files must stay.
        if let current, paths.contains(current.path) {
            result = await Trash.moveApp(current.path)
            guard result.failures.isEmpty else { return result }
            paths.removeAll { $0 == current.path }
        }
        let rest = await Trash.move(paths)
        result.moved.formUnion(rest.moved)
        result.failures += rest.failures
        related?.removeAll { result.moved.contains($0.id) }
        selected.subtract(result.moved)
        if let current, result.moved.contains(current.path) {
            apps?.removeAll { $0.path == current.path }
            if related?.isEmpty != false { choose(nil) } else { appItem = nil }
        }
        return result
    }
}

struct AppsView: View {
    @Environment(AppsModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let candidates = [model.appItem].compactMap { $0 } + (model.related ?? []).map(\.item)
        ToolPage(title: "Uninstall Apps",
                 subtitle: "Removes an app together with the files it keeps in your Library.",
                 busy: model.apps == nil ? "Finding apps…" : nil,
                 selected: candidates.filter { model.selected.contains($0.path) },
                 actionTitle: "Uninstall…",
                 caution: "This includes the app's settings and any data it stores in its own folders.", remove: model.remove) {
            Button("Look Again", systemImage: "arrow.clockwise") { Task { await model.refresh() } }.labelStyle(.iconOnly).help("Look again")
        } content: {
            HSplitView {
                appList.frame(minWidth: 240, idealWidth: 300, maxWidth: 420, maxHeight: .infinity)
                details.frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task { await model.load() }
    }

    private var appList: some View {
        @Bindable var model = model
        let apps = (model.apps ?? [])
            .filter { model.search.isEmpty || $0.name.localizedCaseInsensitiveContains(model.search) }
            .sorted { (model.sizes[$0.path] ?? -1, $1.name) > (model.sizes[$1.path] ?? -1, $0.name) }
        return VStack(spacing: 0) {
            TextField("Filter apps", text: $model.search).textFieldStyle(.roundedBorder).padding(8)
            List(apps, selection: Binding { model.current?.id } set: { id in model.choose(apps.first { $0.id == id }) }) { app in
                HStack {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: app.path)).resizable().frame(width: 24, height: 24)
                    Text(app.name).lineLimit(1)
                    Spacer()
                    Text(model.sizes[app.path].map(formatBytes) ?? "…").monospacedDigit().foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private var details: some View {
        @Bindable var model = model
        if let app = model.current {
            if let related = model.related {
                List {
                    if let item = model.appItem {
                        Section(AppsModel.isRunning(app) ? "\(app.name) is open. Quit it before uninstalling." : app.name) {
                            FindingRow(item: item, isOn: Binding($model.selected, contains: item.path))
                        }
                    }
                    let certain = related.filter(\.isCertain), possible = related.filter { !$0.isCertain }
                    if !certain.isEmpty {
                        Section("Its files") { ForEach(certain) { FindingRow(item: $0.item, isOn: Binding($model.selected, contains: $0.id)) } }
                    }
                    if !possible.isEmpty {
                        Section("Possibly its files, or shared with other apps") {
                            ForEach(possible) { FindingRow(item: $0.item, isOn: Binding($model.selected, contains: $0.id)) }
                        }
                    }
                }
            } else {
                ProgressView()
            }
        } else {
            ContentUnavailableView("Choose an app", systemImage: "app.dashed", description: Text("You'll see everything that goes with it before anything is removed."))
        }
    }
}
