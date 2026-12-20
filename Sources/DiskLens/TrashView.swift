import AppKit
import DiskLensCore
import SwiftUI

@MainActor @Observable
final class TrashModel {
    private(set) var contents: TrashBin.Contents?
    private(set) var isEmptying = false
    private(set) var result: String?
    var failure: String?

    private func bin() -> TrashBin {
        TrashBin.standard(volumes: Volume.mounted().map(\.url.path))
    }

    func refresh() async {
        guard !isEmptying else { return }
        let bin = bin()
        contents = await Task.detached(priority: .userInitiated) { await bin.contents() }.value
    }

    func clearResult() { result = nil }

    func empty(_ items: [CleanupItem]) async {
        guard !isEmptying, !items.isEmpty else { return }
        isEmptying = true
        result = nil
        let bin = bin()
        let outcome = await Task.detached(priority: .userInitiated) { bin.delete(items) }.value
        isEmptying = false
        if outcome.deleted > 0 {
            result = "Deleted \(outcome.deleted == 1 ? "1 item" : "\(outcome.deleted.formatted()) items") · \(formatBytes(outcome.freed))"
        }
        if let first = outcome.failures.first {
            failure = outcome.failures.count == 1
                ? "“\(first.name)” couldn't be deleted. \(first.reason)"
                : "\(outcome.failures.count.formatted()) items couldn't be deleted. The first was “\(first.name)”: \(first.reason)"
        }
        await refresh()
    }
}

struct TrashView: View {
    @Environment(AppModel.self) private var app
    @Environment(TrashModel.self) private var model
    @State private var confirming: [CleanupItem] = []
    @State private var isConfirming = false

    var body: some View {
        @Bindable var model = model
        let items = model.contents?.items ?? []
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Trash").font(.title2.weight(.semibold))
                    Text("Files here still take up space until you empty the Trash.").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Open in Finder") { Trash.open() }
            }
            .padding(16)
            Divider()
            Group {
                if model.contents == nil {
                    ProgressView("Checking the Trash…")
                } else if items.isEmpty, model.contents?.isBlocked == true {
                    ContentUnavailableView {
                        Label("DiskLens can't see the Trash", systemImage: "lock.shield")
                    } description: {
                        Text("Turn on Full Disk Access for DiskLens and reopen it, or empty the Trash in Finder.")
                    } actions: {
                        Button("Open Settings") { Permissions.openSettings() }
                    }
                } else if items.isEmpty {
                    ContentUnavailableView("The Trash is empty", systemImage: "trash")
                } else {
                    List(items) { item in
                        HStack {
                            Text(item.name).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(formatFiles(item.fileCount)).foregroundStyle(.secondary)
                            Text(formatBytes(item.size)).frame(width: 80, alignment: .trailing)
                        }
                        .monospacedDigit()
                        .help(item.path)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack(spacing: 10) {
                if model.isEmptying {
                    ProgressView().controlSize(.small)
                    Text("Emptying the Trash…")
                } else if let result = model.result {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text(result)
                }
                Spacer()
                if !items.isEmpty {
                    Text("\(items.count == 1 ? "1 item" : "\(items.count.formatted()) items") · \(formatBytes(model.contents?.size ?? 0))")
                        .monospacedDigit().foregroundStyle(.secondary)
                }
                Button("Empty Trash…", systemImage: "trash.slash") {
                    confirming = items
                    isConfirming = true
                }
                .buttonStyle(.borderedProminent).tint(.red)
                .disabled(items.isEmpty || model.isEmptying)
            }
            .padding(.horizontal, 16).frame(height: 52)
        }
        .task {
            model.clearResult()
            await model.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await model.refresh() }
        }
        .alert("Permanently delete \(confirming.count == 1 ? "1 item" : "\(confirming.count.formatted()) items") in the Trash?",
               isPresented: $isConfirming) {
            Button("Empty Trash", role: .destructive) {
                let items = confirming
                Task {
                    await model.empty(items)
                    app.refreshVolumes()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This includes everything in your Trash, not just items from DiskLens: \(formatBytes(confirming.reduce(0) { $0 + $1.size })). You can't undo this.")
        }
        .alert("Some items are still in the Trash", isPresented: Binding { model.failure != nil } set: { if !$0 { model.failure = nil } }) {
            Button("OK") {}
        } message: { Text(model.failure ?? "") }
    }
}
