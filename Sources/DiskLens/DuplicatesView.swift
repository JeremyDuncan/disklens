import DiskLensCore
import SwiftUI

@MainActor @Observable
final class DuplicatesModel {
    enum Order: String, CaseIterable, Identifiable {
        case recoverable = "Most space to free", largest = "Largest files", smallest = "Smallest files"
        case copies = "Most copies", name = "Name"
        var id: String { rawValue }
    }

    private(set) var groups: [DuplicateGroup]?
    private(set) var progress = 0.0
    private(set) var isComparing = false
    var selected: Set<String> = []
    var order = Order.recoverable { didSet { groups = groups.map(sorted) } }
    private var version = -1

    func load(_ index: FolderIndex) async {
        guard groups == nil || version != index.version else { return }
        version = index.version
        (groups, selected, progress, isComparing) = (nil, [], 0, false)
        let tree = await index.tree()
        guard !Task.isCancelled else { return }
        isComparing = true
        let found = await DuplicateFinder.find(in: tree) { value in
            Task { @MainActor in self.progress = max(self.progress, value) }
        }
        if !Task.isCancelled { groups = sorted(found) }
    }

    var selectedItems: [CleanupItem] { (groups ?? []).flatMap(\.files).map(\.item).filter { selected.contains($0.path) } }
    var freed: Int64 { (groups ?? []).reduce(0) { $0 + $1.freed(byRemoving: selected) } }

    /// Keeps one file per group, the oldest or the newest.
    func selectExtras(keepingOldest: Bool) {
        selected = Set((groups ?? []).flatMap { keepingOldest ? $0.files.dropFirst() : $0.files.dropLast() }.map(\.id))
    }

    func selectEverything() { selected = Set((groups ?? []).flatMap(\.files).map(\.id)) }

    /// Files that would have no copy left.
    var lostCompletely: Int {
        (groups ?? []).count { $0.files.allSatisfy { selected.contains($0.id) } }
    }

    private func sorted(_ groups: [DuplicateGroup]) -> [DuplicateGroup] {
        func size(_ group: DuplicateGroup) -> Int64 { group.files[0].item.size }
        func name(_ group: DuplicateGroup) -> String { group.files[0].item.name }
        return switch order {
        case .recoverable: groups.map { ($0, $0.recoverable) }.sorted { $0.1 > $1.1 }.map(\.0)
        case .largest: groups.sorted { size($0) > size($1) }
        case .smallest: groups.sorted { size($0) < size($1) }
        case .copies: groups.sorted { ($0.files.count, size($0)) > ($1.files.count, size($1)) }
        case .name: groups.sorted { name($0).localizedStandardCompare(name($1)) == .orderedAscending }
        }
    }

    func remove(_ items: [CleanupItem]) async -> Trash.Result {
        let groups = groups ?? []
        let paths = Set(items.map(\.path))
        let safe = await Task.detached { DuplicateFinder.safeToRemove(paths, from: groups, allowingLast: true) }.value
        var result = await Trash.move(items.map(\.path).filter(safe.contains))
        for item in items where !safe.contains(item.path) {
            result.failures.append((item.name, "It or its other copies changed since they were compared. Look again first."))
        }
        let moved = result.moved
        self.groups = groups.compactMap { group in
            let left = group.files.filter { !moved.contains($0.id) }
            return left.count > 1 ? DuplicateGroup(id: group.id, files: left) : nil
        }
        selected.subtract(moved)
        return result
    }
}

struct DuplicatesView: View {
    @Environment(DuplicatesModel.self) private var model
    @Environment(FolderIndex.self) private var index

    var body: some View {
        @Bindable var model = model
        let groups = model.groups ?? []
        ToolPage(title: "Duplicates",
                 subtitle: groups.isEmpty ? "Files with exactly the same contents, 1 MB and up."
                    : "\(groups.count.formatted()) sets of identical files. Keeping one of each frees up to \(formatBytes(groups.reduce(0) { $0 + $1.recoverable })).",
                 busy: model.groups == nil ? (model.isComparing ? "Comparing file contents…" : "Scanning \(index.folder.lastPathComponent)…") : nil,
                 progress: model.isComparing ? model.progress : nil,
                 empty: groups.isEmpty ? "No duplicates found" : nil,
                 selected: model.selectedItems, freed: model.freed,
                 caution: caution, remove: model.remove) {
            Menu("Select") {
                Button("All Extra Copies (Keep Oldest)") { model.selectExtras(keepingOldest: true) }
                Button("All Extra Copies (Keep Newest)") { model.selectExtras(keepingOldest: false) }
                Divider()
                Button("Every Copy (Keep None)") { model.selectEverything() }
                Divider()
                Button("None") { model.selected = [] }
            }
            .disabled(groups.isEmpty)
            Picker("Sort by", selection: $model.order) { ForEach(DuplicatesModel.Order.allCases) { Text($0.rawValue).tag($0) } }
            FolderPicker()
        } content: {
            List(groups) { group in
                Section {
                    ForEach(group.files) { file in
                        FindingRow(item: file.item, isOn: Binding($model.selected, contains: file.id),
                                   detail: file.item.lastChanged.formatted(date: .abbreviated, time: .omitted))
                    }
                } header: {
                    let keepsNone = group.files.allSatisfy { model.selected.contains($0.id) }
                    Text("\(group.files.count) copies" + (group.recoverable == 0 ? " · already share storage, so removing them frees nothing"
                                                          : " · \(formatBytes(group.recoverable)) can be freed")
                         + (keepsNone ? " · no copy will be left" : ""))
                        .foregroundStyle(keepsNone ? .orange : .secondary)
                }
            }
        }
        .task(id: index.version) { await model.load(index) }
    }

    private var caution: String {
        switch model.lostCompletely {
        case 0: "One copy of each file stays."
        case 1: "Warning: 1 file is selected in every place it was found, so no copy will be left."
        case let count: "Warning: \(count.formatted()) files are selected in every place they were found, so no copy will be left."
        }
    }
}
