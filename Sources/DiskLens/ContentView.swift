import DiskLensCore
import QuickLook
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var hasFullAccess = Permissions.hasFullDiskAccess
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            Sidebar().navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 300)
        } detail: {
            VStack(spacing: 0) {
                if !hasFullAccess { accessBanner }
                switch model.screen {
                case .map: if model.hasScan { scanView } else { welcome }
                case .clean: CleanView()
                case .duplicates: DuplicatesView()
                case .oldFiles: OldFilesView()
                case .stale: StaleView()
                case .projects: ProjectsView()
                case .apps: AppsView()
                case .leftovers: LeftoversView()
                case .privacy: PrivacyView()
                case .sensitive: SensitiveView()
                case .protected: ProtectedView()
                case .trash: TrashView()
                case .changes: ChangesView()
                case .monitor: SpaceMonitorView()
                case .wipe: WipeView()
                }
            }
        }
        .navigationTitle(model.screen != .map ? model.screen.title : model.hasScan ? model.breadcrumbs.first.map(displayName) ?? "DiskLens" : "DiskLens")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if model.phase == .scanning {
                    Button("Stop", systemImage: "stop.fill") { model.stop() }.help("Stop scanning")
                } else {
                    Button("Rescan", systemImage: "arrow.clockwise") { model.rescan() }
                        .disabled(!model.hasScan).help("Scan again")
                }
            }
        }
        .searchable(text: $model.searchText, prompt: "Find files and folders")
        .quickLookPreview($model.quickLookURL)
        .onChange(of: scenePhase) { hasFullAccess = Permissions.hasFullDiskAccess }
        .alert("Move \(model.pendingTrash?.title ?? "") to the Trash?",
               isPresented: Binding { model.pendingTrash != nil } set: { if !$0 { model.pendingTrash = nil } },
               presenting: model.pendingTrash) { item in
            Button("Move to Trash", role: .destructive) { model.confirmTrash(item) }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text(item.message)
        }
        .alert("DiskLens", isPresented: Binding { model.notice != nil } set: { if !$0 { model.notice = nil } }) {
            Button("OK") {}
        } message: {
            Text(model.notice ?? "")
        }
    }

    private var accessBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.shield").foregroundStyle(.orange)
            Text("Without Full Disk Access, some folders can't be measured and macOS may ask about others one by one. Reopen DiskLens after turning it on.")
                .font(.callout).lineLimit(2)
            Spacer()
            Button("Open Settings") { Permissions.openSettings() }
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(.orange.opacity(0.1))
    }

    private var welcome: some View {
        ContentUnavailableView {
            Label("See what's using your disk", systemImage: "square.grid.3x3.square")
        } description: {
            Text("Choose a disk or folder. DiskLens only reads file names and sizes, and nothing leaves your Mac.")
        } actions: {
            if let volume = model.volumes.first {
                Button("Scan \(volume.name)") { model.scan(volume.url) }.buttonStyle(.borderedProminent)
            }
            Button("Choose Folder…") { model.chooseFolder() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var scanView: some View {
        VStack(spacing: 0) {
            Breadcrumbs()
            Divider()
            HSplitView {
                TreemapView().frame(minWidth: 300, maxWidth: .infinity, maxHeight: .infinity).layoutPriority(1)
                BrowserPanel().frame(minWidth: 380, idealWidth: 400, maxWidth: 600, maxHeight: .infinity)
            }
            Divider()
            StatusBar()
        }
    }
}

@MainActor func displayName(_ entry: Entry) -> String {
    entry.name == "/" ? Volume.mounted().first { $0.url.path == "/" }?.name ?? "/" : entry.name
}

private struct Sidebar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List {
            Section("Disks") {
                ForEach(model.volumes) { volume in
                    Button { model.scan(volume.url) } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Label(volume.name, systemImage: volume.url.path == "/" ? "internaldrive" : "externaldrive")
                            ProgressView(value: Double(volume.used), total: Double(volume.total))
                            Text("\(formatBytes(volume.free)) free of \(formatBytes(volume.total))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 3).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).help("Scan \(volume.name)")
                }
            }
            if model.hasScan { tool(.map) }
            Section("Free Up Space") {
                ForEach(Screen.cleanup, id: \.self, content: tool)
            }
            Section("Privacy") {
                ForEach(Screen.privacyTools, id: \.self, content: tool)
            }
            Section("Tools") {
                ForEach(Screen.tools, id: \.self, content: tool)
            }
            Section("Folders") {
                folder("Home", "house", "")
                folder("Downloads", "arrow.down.circle", "Downloads")
                folder("Documents", "doc", "Documents")
                folder("Library", "books.vertical", "Library")
                Button { model.chooseFolder() } label: { Label("Choose Folder…", systemImage: "folder.badge.plus") }
                    .buttonStyle(.plain)
            }
        }
    }

    private func tool(_ screen: Screen) -> some View {
        Button { model.screen = screen } label: {
            Label(screen.title, systemImage: screen.symbol).fontWeight(model.screen == screen ? .semibold : .regular)
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(RoundedRectangle(cornerRadius: 6).fill(model.screen == screen ? Color.accentColor.opacity(0.2) : .clear))
    }

    private func folder(_ title: String, _ icon: String, _ path: String) -> some View {
        Button { model.scan(URL.homeDirectory.appending(path: path)) } label: {
            Label(title, systemImage: icon).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct Breadcrumbs: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 10) {
            Button("Enclosing Folder", systemImage: "chevron.up") { model.zoomOut() }
                .labelStyle(.iconOnly).disabled(model.breadcrumbs.count < 2).help("Enclosing folder (⌘↑)")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(model.breadcrumbs) { entry in
                        if entry.id != FileTree.root {
                            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                        }
                        Button(displayName(entry)) { model.zoom(to: entry.id) }
                            .buttonStyle(.plain).fontWeight(entry.id == model.focus ? .semibold : .regular)
                    }
                }
            }
            .defaultScrollAnchor(.trailing, for: .sizeChanges)
            if let focus = model.focusEntry {
                Text("\(formatBytes(focus.size)) · \(formatFiles(focus.fileCount))")
                    .monospacedDigit().foregroundStyle(.secondary).fixedSize()
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }
}

private struct StatusBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 10) {
            if model.selectedItems.count > 1 {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint)
                Text("\(model.selectedItems.count.formatted()) items selected").fontWeight(.medium)
                Text(formatBytes(model.selectedItems.reduce(0) { $0 + $1.size })).monospacedDigit().foregroundStyle(.secondary)
                Spacer()
                Button("Clear") { model.select(nil) }
                Button("Move to Trash…", systemImage: "trash") { model.requestTrash() }
                    .buttonStyle(.borderedProminent).tint(.red)
            } else if let selected = model.selection {
                Image(systemName: symbol(for: selected)).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(selected.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    Text(model.selectionPath).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
                Spacer()
                if let modified = selected.modified {
                    Text("Modified \(modified.formatted(date: .abbreviated, time: .omitted))")
                        .font(.caption).foregroundStyle(.secondary).fixedSize()
                }
                Text(formatBytes(selected.size)).monospacedDigit().fontWeight(.semibold).fixedSize()
                Group {
                    Button("Quick Look", systemImage: "eye") { model.toggleQuickLook() }.help("Quick Look")
                    Button("Reveal in Finder", systemImage: "folder") { model.revealInFinder() }.help("Reveal in Finder")
                    Button("Move to Trash", systemImage: "trash") { model.requestTrash() }.help("Move to Trash")
                }
                .labelStyle(.iconOnly)
            } else if let message = model.lastTrashed {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text(message)
                Spacer()
                Text("Empty the Trash to free the space.").foregroundStyle(.secondary)
                Button("Go to Trash") { model.screen = .trash }
            } else {
                scanStatus
            }
        }
        .padding(.horizontal, 12).frame(height: 42)
    }

    @ViewBuilder private var scanStatus: some View {
        let count = formatFiles(model.progress.files)
        if model.phase == .scanning {
            ProgressView().controlSize(.small)
            Text("Scanning · \(count) · \(formatBytes(model.progress.bytes))").monospacedDigit().fixedSize()
            Text(model.progress.currentPath).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            Spacer()
        } else {
            Text("\(model.phase == .stopped ? "Stopped early" : "Scanned") · \(count) in \(model.elapsed.formatted(.number.precision(.fractionLength(1)))) s")
                .monospacedDigit()
            if model.progress.unreadable > 0 {
                Label("\(model.progress.unreadable.formatted()) folders couldn't be read", systemImage: "lock.fill")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let gap = model.unattributed {
                Text(gap >= 0 ? "\(formatBytes(gap)) used but not shown" : "Listed sizes exceed disk use by \(formatBytes(-gap))")
                    .foregroundStyle(.secondary)
                    .help(gap >= 0
                          ? "Space held by snapshots, virtual memory, other macOS volumes, purgeable data, and folders DiskLens couldn't read."
                          : "Copies made by macOS can share the same storage, so adding up file sizes counts it more than once.")
            }
        }
    }
}
