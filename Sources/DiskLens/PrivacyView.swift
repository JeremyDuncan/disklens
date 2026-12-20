import AppKit
import DiskLensCore
import SwiftUI

@MainActor @Observable
final class PrivacyModel {
    private(set) var traces: [PrivacyTrace]?
    var selected: Set<String> = []

    func load() async {
        traces = await Task.detached(priority: .userInitiated) { await PrivacyFinder.find() }.value
        selected.formIntersection(Set((traces ?? []).map(\.id)))
    }

    /// ToolPage counts and names its selection as items, so each trace stands in as one.
    var selectedItems: [CleanupItem] {
        (traces ?? []).filter { selected.contains($0.id) }.map { CleanupItem(path: $0.id, size: $0.size, fileCount: $0.paths.count, lastChanged: .now) }
    }

    var includesPreviews: Bool { (traces ?? []).contains { $0.action == .resetPreviews && selected.contains($0.id) } }

    static func isRunning(_ appID: String?) -> Bool {
        appID.map { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty } ?? false
    }

    func remove(_ items: [CleanupItem]) async -> Trash.Result {
        let ids = Set(items.map(\.path))
        var result = Trash.Result()
        for trace in (traces ?? []) where ids.contains(trace.id) {
            // Checked for each one, because a browser may be opened meanwhile.
            if Self.isRunning(trace.appID) {
                result.failures.append((trace.id, "Quit the browser first, then try again."))
                continue
            }
            if trace.action == .resetPreviews {
                if await Self.run("/usr/bin/qlmanage", "-r", "cache") { result.moved.insert(trace.id) }
                else { result.failures.append((trace.id, "macOS couldn't clear its preview cache.")) }
                continue
            }
            let outcome = await Trash.move(trace.paths)
            if trace.action == .resetRecents, !outcome.moved.isEmpty {
                // This macOS helper keeps the lists in memory. It restarts by itself and reads them again.
                _ = await Self.run("/usr/bin/killall", "-9", "sharedfilelistd")
            }
            if outcome.failures.isEmpty { result.moved.insert(trace.id) } else { result.failures += outcome.failures }
        }
        selected.subtract(result.moved)
        await load()
        return result
    }

    private static func run(_ tool: String, _ arguments: String...) async -> Bool {
        await Task.detached {
            let process = Process()
            process.executableURL = URL(filePath: tool)
            process.arguments = arguments
            (process.standardOutput, process.standardError) = (FileHandle.nullDevice, FileHandle.nullDevice)
            guard (try? process.run()) != nil else { return false }
            process.waitUntilExit()
            return process.terminationStatus == 0
        }.value
    }
}

struct PrivacyView: View {
    @Environment(PrivacyModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let traces = model.traces ?? []
        let groups = traces.reduce(into: [String]()) { if $0.last != $1.group { $0.append($1.group) } }
        ToolPage(title: "Privacy Cleaner",
                 subtitle: "Traces of what you've done. Saved passwords, bookmarks and autofill are never touched.",
                 busy: model.traces == nil ? "Looking for traces…" : nil,
                 selected: model.selectedItems, actionTitle: "Clear…",
                 caution: "If your browser syncs, clearing may reach your other devices, or synced history may come back. The data still exists until you empty the Trash."
                    + (model.includesPreviews ? " Saved file previews are the exception: they are cleared right away and can't be put back." : ""),
                 remove: model.remove) {
            Button("Look Again", systemImage: "arrow.clockwise") { Task { await model.load() } }.labelStyle(.iconOnly).help("Look again")
        } content: {
            List {
                ForEach(groups, id: \.self) { group in
                    let items = traces.filter { $0.group == group }
                    Section {
                        ForEach(items) { row($0) }
                    } header: {
                        HStack {
                            Text(group)
                            if PrivacyModel.isRunning(items.first?.appID) {
                                Text("Open. Quit it before clearing.").foregroundStyle(.orange)
                            }
                        }
                    } footer: {
                        if group.hasPrefix("Firefox") {
                            Text("Firefox keeps history in the same file as bookmarks, so clear history in Firefox itself.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Section("Safari") {
                    HStack {
                        Text("macOS manages Safari's data and syncs it with iCloud. In Safari, choose History > Clear History.")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Open Safari") {
                            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari") {
                                NSWorkspace.shared.openApplication(at: url, configuration: .init())
                            }
                        }
                    }
                }
            }
        }
        .task { await model.load() }
    }

    private func row(_ trace: PrivacyTrace) -> some View {
        @Bindable var model = model
        return HStack(spacing: 10) {
            Toggle(isOn: Binding($model.selected, contains: trace.id)) {
                HStack(spacing: 10) {
                    Image(systemName: trace.symbol).frame(width: 22).foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(trace.title)
                        Text(trace.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
            }
            Spacer()
            if trace.size > 0 { Text(formatBytes(trace.size)).monospacedDigit() }
        }
        .padding(.vertical, 2)
        .contextMenu {
            if let first = trace.paths.first {
                Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: first)]) }
            }
        }
    }
}
