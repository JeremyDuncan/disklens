import AppKit
import DiskLensCore
import SwiftUI

@MainActor @Observable
final class LeftoversModel {
    private(set) var items: [CleanupItem]?
    var selected: Set<String> = []

    func load() async {
        items = await Task.detached(priority: .userInitiated) {
            await Uninstaller.leftovers(installed: Uninstaller.installedApps(),
                                        isKnown: { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil })
        }.value
        selected.formIntersection(Set((items ?? []).map(\.path)))
    }

    func remove(_ chosen: [CleanupItem]) async -> Trash.Result {
        let result = await Trash.move(chosen.map(\.path))
        items?.removeAll { result.moved.contains($0.path) }
        selected.subtract(result.moved)
        return result
    }
}

struct LeftoversView: View {
    @Environment(LeftoversModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let items = model.items ?? []
        ToolPage(title: "App Leftovers",
                 subtitle: "Files that seem to belong to apps you've removed. Check each one, because DiskLens can't be certain.",
                 busy: model.items == nil ? "Looking for leftovers…" : nil,
                 empty: items.isEmpty ? "No leftovers found" : nil,
                 selected: items.filter { model.selected.contains($0.path) },
                 caution: "If you reinstall one of these apps, it starts without its old settings and data.", remove: model.remove) {
            let all = Set(items.map(\.path))
            Button(!all.isEmpty && all.isSubset(of: model.selected) ? "Select None" : "Select All") {
                model.selected = all.isSubset(of: model.selected) ? [] : all
            }
            .disabled(items.isEmpty)
            Button("Look Again", systemImage: "arrow.clockwise") { Task { await model.load() } }.labelStyle(.iconOnly).help("Look again")
        } content: {
            List(items) { item in
                FindingRow(item: item, isOn: Binding($model.selected, contains: item.path),
                           detail: item.path.contains("/LaunchAgents/") ? "Starts a program that no longer exists"
                               : "Last changed \(item.lastChanged.formatted(date: .abbreviated, time: .omitted))")
            }
        }
        // Looks again on each visit, since an app may have been uninstalled meanwhile.
        .task { await model.load() }
    }
}
