import DiskLensCore
import SwiftUI

@MainActor @Observable
final class ProjectsModel {
    private(set) var projects: [Project]?
    var selected: Set<String> = []
    var staleness = Staleness.halfYear
    private var version = -1

    func load(_ index: FolderIndex) async {
        guard projects == nil || version != index.version else { return }
        version = index.version
        (projects, selected) = (nil, [])
        let tree = await index.tree()
        let found = await Task.detached(priority: .userInitiated) { 
            ProjectFinder.find(in: tree).compactMap { project in
                let allowed = project.items.filter { TrashPolicy.refusal(for: $0.path) == nil }
                return allowed.isEmpty ? nil : Project(path: project.path, lastActivity: project.lastActivity, items: allowed)
            }
        }.value
        if !Task.isCancelled { projects = found }
    }

    var shown: [Project] { (projects ?? []).filter { staleness.includes($0.lastActivity) } }

    func remove(_ items: [CleanupItem]) async -> Trash.Result {
        let result = await Trash.move(items.map(\.path))
        projects = projects?.compactMap { project in
            let left = project.items.filter { !result.moved.contains($0.path) }
            return left.isEmpty ? nil : Project(path: project.path, lastActivity: project.lastActivity, items: left)
        }
        selected.subtract(result.moved)
        return result
    }
}

struct ProjectsView: View {
    @Environment(ProjectsModel.self) private var model
    @Environment(FolderIndex.self) private var index

    var body: some View {
        @Bindable var model = model
        let shown = model.shown
        let items = shown.flatMap(\.items)
        ToolPage(title: "Code Projects", subtitle: "Packages and build output that your tools can recreate. Your code isn't touched.",
                 busy: model.projects == nil ? "Scanning \(index.folder.lastPathComponent)…" : nil,
                 empty: shown.isEmpty ? "No projects idle for that long" : nil,
                 selected: items.filter { model.selected.contains($0.path) },
                 caution: "To work on these projects again, reinstall their packages first, for example with npm install.", remove: model.remove) {
            Button(items.allSatisfy { model.selected.contains($0.path) } && !items.isEmpty ? "Select None" : "Select All") {
                let all = Set(items.map(\.path))
                model.selected = all.isSubset(of: model.selected) ? [] : all
            }
            .disabled(items.isEmpty)
            Picker("Idle for", selection: $model.staleness) { ForEach(Staleness.allCases) { Text($0.title).tag($0) } }
            FolderPicker()
        } content: {
            List(shown) { project in
                ForEach(project.items) { item in
                    FindingRow(item: item, isOn: Binding($model.selected, contains: item.path), title: project.name,
                               note: item.name == "bundle" ? "vendor/bundle" : item.name,
                               detail: "Last worked on \(project.lastActivity.formatted(date: .abbreviated, time: .omitted))")
                }
            }
        }
        .task(id: index.version) { await model.load(index) }
    }
}
