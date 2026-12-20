import AppKit
import DiskLensCore
import SwiftUI

@MainActor @Observable
final class CleanModel {
    enum Phase { case idle, searching, ready, cleaning }
    enum Age: Int, CaseIterable, Identifiable {
        case any = 0, month = 30, quarter = 90, year = 365
        var id: Int { rawValue }
        var title: String {
            switch self {
            case .any: "Any age"
            case .month: "30+ days"
            case .quarter: "90+ days"
            case .year: "1+ year"
            }
        }
    }

    private(set) var phase = Phase.idle
    private(set) var groups: [CleanupGroup] = []
    private(set) var result: String?
    var failure: String?
    var age = Age.month
    /// The user's explicit choices; everything else follows the default of its group.
    private var choices: [String: Bool] = [:]
    private var openApps: Set<String> = []

    func items(in group: CleanupGroup) -> [CleanupItem] {
        let cutoff = Date(timeIntervalSinceNow: -Double(age.rawValue) * 86_400)
        return age == .any ? group.items : group.items.filter { $0.lastChanged < cutoff }
    }

    func isInUse(_ item: CleanupItem) -> Bool { openApps.contains(item.name.lowercased()) }

    func isSelected(_ item: CleanupItem, in group: CleanupGroup) -> Bool {
        choices[item.id] ?? (group.rule.isSelectedByDefault && !isInUse(item))
    }

    func set(_ items: [CleanupItem], selected: Bool) {
        for item in items { choices[item.id] = selected }
    }

    var selected: [CleanupItem] {
        groups.flatMap { group in items(in: group).filter { isSelected($0, in: group) } }
    }

    func search() async {
        guard phase != .searching, phase != .cleaning else { return }
        phase = .searching
        result = nil
        await reload()
        phase = .ready
    }

    private func reload() async {
        openApps = Set(NSWorkspace.shared.runningApplications.flatMap {
            [$0.bundleIdentifier, $0.localizedName].compactMap { $0?.lowercased() }
        })
        groups = await Task.detached(priority: .userInitiated) { await CleanupFinder.find(CleanupRule.standard()) }.value
    }

    func clean(_ items: [CleanupItem]) async {
        phase = .cleaning
        let outcome = await Trash.move(items.map(\.path))
        let size = items.filter { outcome.moved.contains($0.path) }.reduce(Int64(0)) { $0 + $1.size }
        choices = [:]
        await reload()
        result = outcome.moved.isEmpty ? nil : "Moved \(outcome.moved.count == 1 ? "1 item" : "\(outcome.moved.count.formatted()) items") to the Trash · \(formatBytes(size))"
        failure = outcome.failureMessage
        phase = .ready
    }
}

struct CleanView: View {
    @Environment(AppModel.self) private var app
    @Environment(CleanModel.self) private var model
    @State private var confirming: [CleanupItem] = []
    @State private var isConfirming = false

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Clear out old clutter").font(.title2.weight(.semibold))
                    Text("Everything goes to the Trash first, so you can put it back.").foregroundStyle(.secondary)
                }
                Spacer()
                Picker("Not changed for", selection: $model.age) {
                    ForEach(CleanModel.Age.allCases) { Text($0.title).tag($0) }
                }
                .fixedSize()
                Button("Look Again", systemImage: "arrow.clockwise") { Task { await model.search() } }
                    .disabled(model.phase != .ready)
            }
            .padding(16)
            Divider()
            if model.phase == .idle || model.phase == .searching {
                ProgressView("Looking for clutter…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(model.groups) { GroupRow(group: $0) }
                }
                .disabled(model.phase == .cleaning)
            }
            Divider()
            footer
        }
        .task { if model.phase == .idle { await model.search() } }
        .alert("Move \(confirming.count == 1 ? "1 item" : "\(confirming.count.formatted()) items") to the Trash?", isPresented: $isConfirming) {
            Button("Move to Trash", role: .destructive) {
                let items = confirming
                Task { await model.clean(items) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            let open = confirming.filter(model.isInUse).map(\.name)
            Text("\(formatBytes(confirming.reduce(0) { $0 + $1.size })) in total. Some apps may start slowly once while they rebuild their caches."
                 + (open.isEmpty ? "" : "\n\nQuit these apps first: \(open.prefix(5).joined(separator: ", "))")
                 + "\n\nSpace is freed only when you empty the Trash.")
        }
        .alert("Some items were left in place", isPresented: Binding { model.failure != nil } set: { if !$0 { model.failure = nil } }) {
            Button("OK") {}
        } message: { Text(model.failure ?? "") }
    }

    private var footer: some View {
        let selected = model.selected
        return HStack(spacing: 10) {
            if model.phase == .cleaning {
                ProgressView().controlSize(.small)
                Text("Moving to the Trash…")
            } else if let result = model.result {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text(result)
                Button("Go to Trash") { app.screen = .trash }
            }
            Spacer()
            Text("\(selected.count.formatted()) selected · \(formatBytes(selected.reduce(0) { $0 + $1.size }))")
                .monospacedDigit().foregroundStyle(.secondary)
            Button("Clean…", systemImage: "sparkles") {
                confirming = selected
                isConfirming = true
            }
            .buttonStyle(.borderedProminent)
            .disabled(selected.isEmpty || model.phase != .ready)
        }
        .padding(.horizontal, 16).frame(height: 52)
    }
}

private struct GroupRow: View {
    @Environment(CleanModel.self) private var model
    let group: CleanupGroup

    var body: some View {
        let items = model.items(in: group)
        let chosen = items.filter { model.isSelected($0, in: group) }
        DisclosureGroup {
            ForEach(items) { item in
                HStack {
                    Toggle(isOn: Binding { model.isSelected(item, in: group) } set: { model.set([item], selected: $0) }) {
                        Text(item.name).lineLimit(1).truncationMode(.middle)
                    }
                    if model.isInUse(item) { Text("App is open").font(.caption).foregroundStyle(.orange) }
                    Spacer()
                    Text(item.lastChanged.formatted(date: .abbreviated, time: .omitted)).font(.caption).foregroundStyle(.secondary)
                    Text(formatBytes(item.size)).monospacedDigit().frame(width: 80, alignment: .trailing)
                }
                .help(item.path)
                .contextMenu {
                    Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: item.path)]) }
                }
            }
        } label: {
            HStack(spacing: 10) {
                Toggle("Select all in \(group.rule.title)", isOn: Binding {
                    !items.isEmpty && chosen.count == items.count
                } set: { model.set(items, selected: $0) })
                .labelsHidden().disabled(items.isEmpty)
                Image(systemName: group.rule.symbol).frame(width: 22).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(group.rule.title).fontWeight(.medium)
                    Text(group.rule.detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 1) {
                    Text(items.isEmpty ? "Nothing found" : formatBytes(items.reduce(0) { $0 + $1.size }))
                        .monospacedDigit().foregroundStyle(items.isEmpty ? .secondary : .primary)
                    if !items.isEmpty {
                        Text("\(chosen.count) of \(items.count) selected").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.vertical, 6)
        }
    }
}
