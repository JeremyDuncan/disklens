import AppKit
import DiskLensCore
import SwiftUI

/// The home (or another) folder, scanned once and shared by the tools that search it.
@MainActor @Observable
final class FolderIndex {
    private(set) var folder = URL.homeDirectory
    /// Changes when there is a new scan, so each tool knows to look again.
    private(set) var version = 0
    private var cached: FileTree?
    private var scan: Task<FileTree, Never>?

    func choose() {
        let panel = NSOpenPanel()
        (panel.canChooseDirectories, panel.canChooseFiles) = (true, false)
        panel.directoryURL = folder
        panel.prompt = "Search Here"
        if panel.runModal() == .OK, let url = panel.url {
            folder = url
            refresh()
        }
    }

    func refresh() {
        (cached, scan) = (nil, nil)
        version += 1
    }

    func tree() async -> FileTree {
        if let cached { return cached }
        if let scan { return await scan.value }
        let path = folder.path
        let started = version
        let task = Task.detached(priority: .userInitiated) { () -> FileTree in
            let scanner = DiskScanner(path: path)
            _ = await scanner.run()
            return scanner.tree
        }
        scan = task
        let tree = await task.value
        if started == version { (cached, scan) = (tree, nil) }
        return tree
    }
}

struct FolderPicker: View {
    @Environment(FolderIndex.self) private var index
    var body: some View {
        Button { index.choose() } label: {
            Label(index.folder == .homeDirectory ? "Home" : index.folder.lastPathComponent, systemImage: "folder")
        }
        .help("Search in \(index.folder.path). Click to choose another folder.")
        Button("Look Again", systemImage: "arrow.clockwise") { index.refresh() }.labelStyle(.iconOnly).help("Look again")
    }
}

/// The common frame of every tool that finds files to remove: header, list, and a
/// footer that confirms, moves the selection to the Trash, and reports the result.
struct ToolPage<Options: View, Content: View>: View {
    @Environment(AppModel.self) private var app
    let title: String
    let subtitle: String
    /// Shown instead of the list while there is nothing to show yet.
    var busy: String?
    var progress: Double?
    var empty: String?
    let selected: [CleanupItem]
    var freed: Int64?
    var actionTitle = "Move to Trash…"
    var caution: String?
    let remove: ([CleanupItem]) async -> Trash.Result
    @ViewBuilder let options: Options
    @ViewBuilder let content: Content

    @State private var confirming: [CleanupItem] = []
    @State private var confirmingSize: Int64 = 0
    @State private var isConfirming = false
    @State private var isRemoving = false
    @State private var result: String?
    @State private var failure: String?

    private var size: Int64 { freed ?? selected.reduce(0) { $0 + $1.size } }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.title2.weight(.semibold))
                    Text(subtitle).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                options.fixedSize().disabled(isRemoving)
            }
            .padding(16)
            Divider()
            Group {
                if let busy {
                    VStack(spacing: 12) {
                        if let progress { ProgressView(value: progress).frame(width: 260) } else { ProgressView() }
                        Text(busy).foregroundStyle(.secondary)
                    }
                } else if let empty {
                    ContentUnavailableView(empty, systemImage: "checkmark.circle")
                } else {
                    content.disabled(isRemoving)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack(spacing: 10) {
                if isRemoving {
                    ProgressView().controlSize(.small)
                    Text("Moving to the Trash…")
                } else if let result {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text(result)
                    Button("Go to Trash") { app.screen = .trash }
                }
                Spacer()
                Text("\(countItems(selected.count)) selected · \(formatBytes(size))").monospacedDigit().foregroundStyle(.secondary)
                Button(actionTitle, systemImage: "trash") {
                    (confirming, confirmingSize, isConfirming) = (selected, size, true)
                }
                .buttonStyle(.borderedProminent).tint(.red)
                .disabled(selected.isEmpty || isRemoving || busy != nil)
            }
            .padding(.horizontal, 16).frame(height: 52)
        }
        .alert("Move \(countItems(confirming.count)) to the Trash?", isPresented: $isConfirming) {
            Button("Move to Trash", role: .destructive) { Task { await run() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            let names = confirming.prefix(5).map(\.name).joined(separator: "\n") + (confirming.count > 5 ? "\nand \((confirming.count - 5).formatted()) more" : "")
            Text("\(names)\n\n" + (caution.map { $0 + "\n\n" } ?? "") + "\(formatBytes(confirmingSize)) is freed when you empty the Trash. Until then you can put everything back.")
        }
        .alert("Some items were left in place", isPresented: Binding { failure != nil } set: { if !$0 { failure = nil } }) {
            Button("OK") {}
        } message: { Text(failure ?? "") }
    }

    private func run() async {
        isRemoving = true
        let outcome = await remove(confirming)
        result = outcome.moved.isEmpty ? nil : "Moved \(countItems(outcome.moved.count)) to the Trash"
        failure = outcome.failureMessage
        isRemoving = false
    }
}

func countItems(_ count: Int) -> String { count == 1 ? "1 item" : "\(count.formatted()) items" }

/// One selectable file, with preview and Finder actions.
struct FindingRow: View {
    @Environment(AppModel.self) private var app
    let item: CleanupItem
    @Binding var isOn: Bool
    var title: String?
    var note: String?
    var detail: String?

    var body: some View {
        HStack(spacing: 10) {
            Toggle(isOn: $isOn) {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(title ?? item.name).lineLimit(1).truncationMode(.middle)
                        if let note {
                            Text(note).font(.caption).foregroundStyle(.secondary)
                                .padding(.horizontal, 5).padding(.vertical, 1).background(.quaternary, in: Capsule())
                        }
                    }
                    Text((item.path as NSString).deletingLastPathComponent.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer()
            if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            Text(formatBytes(item.size)).monospacedDigit().frame(width: 80, alignment: .trailing)
            Button("Quick Look", systemImage: "eye") { app.quickLookURL = URL(filePath: item.path) }
                .labelStyle(.iconOnly).buttonStyle(.borderless).help("Quick Look")
        }
        .help(item.path)
        .contextMenu {
            Button("Quick Look") { app.quickLookURL = URL(filePath: item.path) }
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: item.path)]) }
        }
    }
}

extension Binding where Value == Bool {
    /// Whether `id` is a member of a set.
    @MainActor init(_ set: Binding<Set<String>>, contains id: String) {
        self.init { set.wrappedValue.contains(id) } set: { isOn in
            if isOn { set.wrappedValue.insert(id) } else { set.wrappedValue.remove(id) }
        }
    }
}

/// How long something has gone unused.
enum Staleness: Int, CaseIterable, Identifiable {
    case any = 0, month = 30, halfYear = 182, year = 365, twoYears = 730
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .any: "Any time"
        case .month: "1+ month"
        case .halfYear: "6+ months"
        case .year: "1+ year"
        case .twoYears: "2+ years"
        }
    }
    func includes(_ date: Date) -> Bool { date < Date(timeIntervalSinceNow: -Double(rawValue) * 86_400) }
}
