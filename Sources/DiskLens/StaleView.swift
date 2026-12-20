import DiskLensCore
import SwiftUI

@MainActor @Observable
final class StaleModel {
    private(set) var groups: [StaleGroup]?
    var selected: Set<String> = []
    var staleness = Staleness.year

    func load() async {
        let folder = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location").map { ($0 as NSString).expandingTildeInPath }
        groups = await Task.detached(priority: .userInitiated) { await StaleFinder.find(screenshotFolder: folder) }.value
        selected.formIntersection(Set((groups ?? []).flatMap(\.items).map(\.id)))
    }

    var shown: [StaleGroup] {
        (groups ?? []).map { StaleGroup(kind: $0.kind, items: $0.items.filter { staleness.includes($0.lastUsed) }) }.filter { !$0.items.isEmpty }
    }

    func remove(_ items: [CleanupItem]) async -> Trash.Result {
        let result = await Trash.move(items.map(\.path))
        groups = groups?.map { StaleGroup(kind: $0.kind, items: $0.items.filter { !result.moved.contains($0.id) }) }
        selected.subtract(result.moved)
        return result
    }
}

struct StaleView: View {
    @Environment(StaleModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let shown = model.shown
        ToolPage(title: "Stale Data", subtitle: "Old things that pile up unnoticed. Nothing is selected until you choose it.",
                 busy: model.groups == nil ? "Looking for old data…" : nil,
                 empty: shown.isEmpty ? "Nothing unused for that long" : nil,
                 selected: shown.flatMap(\.items).map(\.item).filter { model.selected.contains($0.path) },
                 caution: "These are your own files and may be the only copy.", remove: model.remove) {
            Picker("Not used for", selection: $model.staleness) { ForEach(Staleness.allCases) { Text($0.title).tag($0) } }
            Button("Look Again", systemImage: "arrow.clockwise") { Task { await model.load() } }.labelStyle(.iconOnly).help("Look again")
        } content: {
            List {
                ForEach(shown) { group in
                    Section {
                        ForEach(group.items) { stale in
                            FindingRow(item: stale.item, isOn: Binding($model.selected, contains: stale.id), title: stale.title,
                                       detail: "Last used \(stale.lastUsed.formatted(date: .abbreviated, time: .omitted))")
                        }
                    } header: {
                        let ids = Set(group.items.map(\.id)), all = ids.isSubset(of: model.selected)
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("\(group.kind.rawValue) · \(countItems(ids.count)) · \(formatBytes(group.items.reduce(0) { $0 + $1.item.size }))")
                                Text(group.kind.caution).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(all ? "Select None" : "Select All") {
                                if all { model.selected.subtract(ids) } else { model.selected.formUnion(ids) }
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }
        }
        .task { if model.groups == nil { await model.load() } }
    }
}
