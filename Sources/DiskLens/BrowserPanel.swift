import DiskLensCore
import SwiftUI

/// The tables beside the treemap.
struct BrowserPanel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            if let results = model.searchResults {
                header("\(results.count == 500 ? "Largest 500" : results.count.formatted()) matches for “\(model.searchText)”")
                EntryTable(entries: results, whole: model.tree?.entry(FileTree.root).size ?? 0, showsLocation: true)
            } else {
                Picker("View", selection: $model.tab) {
                    ForEach(BrowserTab.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().padding(10)
                Divider()
                switch model.tab {
                case .contents:
                    EntryTable(entries: model.contents, whole: model.focusEntry?.size ?? 0)
                    if model.contentsTotal > model.contents.count {
                        header("Largest \(model.contents.count.formatted()) of \(model.contentsTotal.formatted()) items")
                    }
                case .largest:
                    if let highlight = model.highlight { header("\(highlight.title) only") }
                    EntryTable(entries: model.summary.largest, whole: model.focusEntry?.size ?? 0, showsLocation: true)
                case .types:
                    TypesList()
                }
            }
        }
    }

    private func header(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 6)
    }
}

private struct EntryTable: View {
    @Environment(AppModel.self) private var model
    let entries: [Entry]
    let whole: Int64
    var showsLocation = false
    @State private var order = [KeyPathComparator(\Entry.size, order: .reverse)]

    var body: some View {
        Table(entries.sorted(using: order), selection: selection, sortOrder: $order) {
            TableColumn("Name", value: \.name) { entry in
                let holdsSelection = !model.selectedIDs.contains(entry.id) && model.selectionLineage.contains(entry.id)
                Label {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(entry.name).fontWeight(holdsSelection ? .bold : .regular).lineLimit(1).truncationMode(.middle)
                        if showsLocation, let path = model.tree?.path(of: entry.id) {
                            Text((path as NSString).deletingLastPathComponent)
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                        }
                    }
                } icon: {
                    Image(systemName: symbol(for: entry))
                        .foregroundStyle(entry.isDirectory ? Color.secondary : Theme.color(entry.category))
                }
                .help(entry.isUnreadable ? "\(entry.name): DiskLens isn't allowed to read this folder" : entry.name)
            }
            .width(min: 100, ideal: 130)
            TableColumn("Size", value: \.size) { entry in
                VStack(alignment: .trailing, spacing: 2) {
                    Text(formatBytes(entry.size)).monospacedDigit()
                    ShareBar(share: whole > 0 ? Double(entry.size) / Double(whole) : 0, color: .secondary)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 66, ideal: 72, max: 110)
            TableColumn("Files", value: \.fileCount) { entry in
                Text(entry.fileCount.formatted()).monospacedDigit().foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 50, ideal: 56, max: 80)
            TableColumn("") { entry in
                Button("Move to Trash", systemImage: "trash") { model.requestTrash(including: entry.id) }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.secondary)
                    .help(model.selectedIDs.contains(entry.id) && model.selectedItems.count > 1
                          ? "Move \(model.selectedItems.count) items to Trash" : "Move “\(entry.name)” to Trash")
            }
            .width(20)
        }
        .contextMenu(forSelectionType: NodeID.self) { ids in
            if let id = ids.first(where: { $0 == model.selection?.id }) ?? ids.first { ItemMenu(node: id) }
        } primaryAction: { ids in
            if let id = ids.first { model.zoom(to: id) }
        }
    }

    /// Shows exactly what is selected. A folder that merely contains the selection
    /// is bold instead, so that it can't be added to the selection by accident.
    private var selection: Binding<Set<NodeID>> {
        Binding {
            model.selectedIDs.isEmpty ? [] : model.selectedIDs.intersection(entries.map(\.id))
        } set: { new in
            let listed = Set(entries.map(\.id))
            let before = model.selectedIDs.intersection(listed)
            // ⌘-click adds to items selected elsewhere; a plain click starts over.
            let elsewhere = NSEvent.modifierFlags.contains(.command) ? model.selectedIDs.subtracting(listed) : []
            let ids = new.union(elsewhere)
            model.setSelection(ids, primary: new.subtracting(before).first ?? new.first ?? elsewhere.first)
        }
    }
}

private struct ShareBar: View {
    let share: Double
    let color: Color
    var body: some View {
        GeometryReader { geometry in
            Capsule().fill(.quaternary)
            Capsule().fill(color).frame(width: max(1, geometry.size.width * min(1, max(0, share))))
        }
        .frame(height: 3)
    }
}

private struct TypesList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let whole = model.focusEntry?.size ?? 0
        List {
            Section("Click a type to highlight it") {
                ForEach(model.summary.categories) { total in
                    Button {
                        model.highlight = model.highlight == total.category ? nil : total.category
                    } label: {
                        VStack(spacing: 4) {
                            HStack {
                                Swatch(category: total.category)
                                Text(total.category.title)
                                if model.highlight == total.category { Image(systemName: "checkmark").font(.caption.bold()) }
                                Spacer()
                                Text(formatShare(total.size, of: whole)).foregroundStyle(.secondary)
                                Text(formatBytes(total.size)).frame(width: 74, alignment: .trailing)
                            }
                            .monospacedDigit()
                            ShareBar(share: whole > 0 ? Double(total.size) / Double(whole) : 0, color: Theme.color(total.category))
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(model.highlight == total.category ? .isSelected : [])
                }
            }
            Section("Extensions") {
                ForEach(model.summary.extensions) { total in
                    HStack {
                        Text(total.label)
                        Spacer()
                        Text(formatFiles(total.count)).foregroundStyle(.secondary)
                        Text(formatBytes(total.size)).frame(width: 74, alignment: .trailing)
                    }
                    .monospacedDigit()
                }
            }
        }
    }
}
