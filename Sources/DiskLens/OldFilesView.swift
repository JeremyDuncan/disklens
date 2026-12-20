import DiskLensCore
import SwiftUI

@MainActor @Observable
final class OldFilesModel {
    private(set) var files: [OldFile]?
    var selected: Set<String> = []
    var staleness = Staleness.year
    private var version = -1

    func load(_ index: FolderIndex) async {
        guard files == nil || version != index.version else { return }
        version = index.version
        (files, selected) = (nil, [])
        let tree = await index.tree()
        let found = await Task.detached(priority: .userInitiated) { OldFileFinder.find(in: tree) }.value
        if !Task.isCancelled { files = found }
    }

    var shown: [OldFile] { (files ?? []).filter { staleness.includes($0.lastUsed) } }

    func remove(_ items: [CleanupItem]) async -> Trash.Result {
        let result = await Trash.move(items.map(\.path))
        files?.removeAll { result.moved.contains($0.id) }
        selected.subtract(result.moved)
        return result
    }
}

struct OldFilesView: View {
    @Environment(OldFilesModel.self) private var model
    @Environment(FolderIndex.self) private var index

    var body: some View {
        @Bindable var model = model
        let shown = model.shown
        ToolPage(title: "Large & Old Files", subtitle: "Files over 100 MB that haven't been opened, changed or added lately.",
                 busy: model.files == nil ? "Scanning \(index.folder.lastPathComponent)…" : nil,
                 empty: shown.isEmpty ? "No large files unused for that long" : nil,
                 selected: shown.map(\.item).filter { model.selected.contains($0.path) },
                 caution: "These are your own files, so check that you no longer need them.", remove: model.remove) {
            Picker("Not used for", selection: $model.staleness) { ForEach(Staleness.allCases) { Text($0.title).tag($0) } }
            FolderPicker()
        } content: {
            List(shown) { file in
                FindingRow(item: file.item, isOn: Binding($model.selected, contains: file.id),
                           detail: file.lastOpened.map { "Opened \($0.formatted(date: .abbreviated, time: .omitted))" }
                               ?? "No record of opening · last change \(file.lastUsed.formatted(date: .abbreviated, time: .omitted))")
            }
        }
        .task(id: index.version) { await model.load(index) }
    }
}
