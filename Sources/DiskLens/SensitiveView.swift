import DiskLensCore
import SwiftUI

@MainActor @Observable
final class SensitiveModel {
    private(set) var files: [SensitiveFile]?
    var selected: Set<String> = []
    private var version = -1

    func load(_ index: FolderIndex) async {
        guard files == nil || version != index.version else { return }
        version = index.version
        (files, selected) = (nil, [])
        let tree = await index.tree()
        let started = version
        let found = await Task.detached(priority: .userInitiated) { SensitiveFinder.find(in: tree) }.value
        if !Task.isCancelled, started == version { files = found }
    }

    func remove(_ items: [CleanupItem]) async -> Trash.Result {
        let result = await Trash.move(items.map(\.path))
        files?.removeAll { result.moved.contains($0.id) }
        selected.subtract(result.moved)
        return result
    }
}

struct SensitiveView: View {
    @Environment(SensitiveModel.self) private var model
    @Environment(FolderIndex.self) private var index

    var body: some View {
        @Bindable var model = model
        let files = model.files ?? []
        ToolPage(title: "Sensitive Files",
                 subtitle: "Files that could hurt if they leaked. Checked only on this Mac, by name and inside small text files.",
                 busy: model.files == nil ? "Checking \(index.folder.lastPathComponent)…" : nil,
                 empty: files.isEmpty ? "Nothing sensitive found" : nil,
                 selected: files.map(\.item).filter { model.selected.contains($0.path) },
                 caution: "Make sure anything you still need is stored somewhere safe. The files can be read until you empty the Trash.",
                 remove: model.remove) {
            FolderPicker()
        } content: {
            List {
                ForEach(SensitiveFile.Kind.allCases, id: \.self) { kind in
                    let matches = files.filter { $0.kind == kind }
                    if !matches.isEmpty {
                        Section("\(kind.rawValue) · \(matches.count.formatted())") {
                            ForEach(matches) { file in
                                FindingRow(item: file.item, isOn: Binding($model.selected, contains: file.id), detail: file.reason)
                            }
                        }
                    }
                }
            }
        }
        .task(id: index.version) { await model.load(index) }
    }
}
