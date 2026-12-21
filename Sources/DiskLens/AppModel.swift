import AppKit
import DiskLensCore
import Observation

struct Volume: Identifiable, Hashable {
    let url: URL
    let name: String
    let total: Int64
    let free: Int64
    var id: URL { url }
    var used: Int64 { total - free }

    static func mounted() -> [Volume] {
        let keys: [URLResourceKey] = [.volumeLocalizedNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: .skipHiddenVolumes) ?? []
        return urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)), let total = values.volumeTotalCapacity, total > 0
            else { return nil }
            return Volume(url: url, name: values.volumeLocalizedName ?? url.lastPathComponent,
                          total: Int64(total), free: Int64(values.volumeAvailableCapacity ?? 0))
        }
    }
}

enum BrowserTab: String, CaseIterable, Identifiable {
    case contents = "Contents", largest = "Largest", types = "Types"
    var id: String { rawValue }
}

enum Screen {
    case map, clean, duplicates, oldFiles, stale, projects, apps, leftovers, trash
    case privacy, sensitive, changes, monitor, protected, wipe

    static let cleanup: [Screen] = [.clean, .duplicates, .oldFiles, .stale, .projects, .apps, .leftovers, .trash]
    static let privacyTools: [Screen] = [.privacy, .sensitive, .wipe]
    static let tools: [Screen] = [.changes, .monitor, .protected]

    var title: String {
        switch self {
        case .map: "Disk Map"
        case .clean: "Clean"
        case .duplicates: "Duplicates"
        case .oldFiles: "Large & Old Files"
        case .stale: "Stale Data"
        case .projects: "Code Projects"
        case .apps: "Uninstall Apps"
        case .leftovers: "App Leftovers"
        case .privacy: "Privacy Cleaner"
        case .sensitive: "Sensitive Files"
        case .protected: "Protected"
        case .trash: "Trash"
        case .changes: "What Changed"
        case .monitor: "Low Space Alert"
        case .wipe: "Wipe Free Space"
        }
    }

    var symbol: String {
        switch self {
        case .map: "square.grid.3x3.square"
        case .clean: "sparkles"
        case .duplicates: "doc.on.doc"
        case .oldFiles: "clock"
        case .stale: "archivebox"
        case .projects: "hammer"
        case .apps: "app.badge.checkmark"
        case .leftovers: "puzzlepiece.extension"
        case .privacy: "hand.raised"
        case .sensitive: "key"
        case .protected: "lock.shield"
        case .trash: "trash"
        case .changes: "chart.line.uptrend.xyaxis"
        case .monitor: "bell"
        case .wipe: "eraser"
        }
    }
}

@MainActor @Observable
final class AppModel {
    var screen = Screen.map
    enum Phase { case idle, scanning, finished, stopped }

    private(set) var phase = Phase.idle
    private(set) var volumes = Volume.mounted()
    private(set) var tree: FileTree?
    private(set) var target: URL?
    private(set) var progress = ScanProgress()
    private(set) var elapsed: TimeInterval = 0
    /// Space the volume reports as used that the scan could not attribute to files.
    private(set) var unattributed: Int64?

    private(set) var focus: NodeID = FileTree.root
    private(set) var breadcrumbs: [Entry] = []
    private(set) var contents: [Entry] = []
    private(set) var contentsTotal = 0
    private(set) var summary = Summary()
    private(set) var cells: [TreemapCell] = []
    private(set) var searchResults: [Entry]?

    /// The item clicked last; the status bar, Quick Look and Finder act on it.
    private(set) var selection: Entry?
    /// Everything selected, which is what Move to Trash acts on.
    private(set) var selectedIDs: Set<NodeID> = []
    /// The same without items that sit inside another selected folder, largest first.
    private(set) var selectedItems: [Entry] = []
    private(set) var selectionPath = ""
    private(set) var selectionLineage: [NodeID] = []

    var tab = BrowserTab.contents
    var highlight: FileCategory? { didSet { if oldValue != highlight { refreshSummary() } } }
    var searchText = "" { didSet { if oldValue != searchText { search() } } }
    var pendingTrash: PendingTrash?
    var notice: String?
    private(set) var lastTrashed: String?
    var quickLookURL: URL?

    struct PendingTrash {
        let items: [(entry: Entry, path: String)]
        let skipped: [String]

        var size: Int64 { items.reduce(0) { $0 + $1.entry.size } }
        var title: String { items.count == 1 ? "“\(items[0].entry.name)”" : "\(items.count.formatted()) items" }
        var message: String {
            var lines = [formatBytes(size) + " in " + formatFiles(items.reduce(0) { $0 + $1.entry.fileCount })]
            lines += items.prefix(6).map(\.path)
            if items.count > 6 { lines.append("and \((items.count - 6).formatted()) more") }
            if !skipped.isEmpty {
                lines.append("\nSkipped because they are protected: " + skipped.prefix(4).joined(separator: ", ")
                             + (skipped.count > 4 ? " and \(skipped.count - 4) more" : ""))
            }
            if items.contains(where: { $0.path.contains(".app/") }) {
                lines.append("\nThis includes parts of an app, which may stop working without them.")
            }
            lines.append("\nYou can restore from the Trash. Space is freed only when you empty it.")
            return lines.joined(separator: "\n")
        }
    }

    /// Called with each finished scan.
    var onScanFinished: ((FileTree, Int) -> Void)?

    private var scanner: DiskScanner?
    private var canvasSize = CGSize.zero
    private var layoutTask: Task<Void, Never>?
    private var summaryTask: Task<Void, Never>?
    private var searchTask: Task<Void, Never>?
    private var contentsTask: Task<Void, Never>?

    var focusEntry: Entry? { breadcrumbs.last }
    var hasScan: Bool { tree != nil }

    // MARK: Scanning

    func refreshVolumes() { volumes = Volume.mounted() }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Scan"
        panel.message = "Choose a folder to analyze"
        if panel.runModal() == .OK, let url = panel.url { scan(url) }
    }

    func rescan() {
        if let target { scan(target) }
    }

    func stop() { scanner?.cancel() }

    func scan(_ url: URL) {
        screen = .map
        scanner?.cancel()
        for task in [layoutTask, summaryTask, searchTask, contentsTask] { task?.cancel() }
        refreshVolumes()
        let scanner = DiskScanner(path: url.path)
        self.scanner = scanner
        tree = scanner.tree
        target = url
        phase = .scanning
        progress = ScanProgress()
        elapsed = 0
        unattributed = nil
        focus = FileTree.root
        (contents, contentsTotal, summary, cells) = ([], 0, Summary(), [])
        select(nil)
        searchResults = nil
        searchText = ""
        highlight = nil
        tab = .contents
        refreshAll()

        let started = Date()
        Task { [self] in
            let ticker = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(500))
                    guard let self, self.scanner === scanner, self.phase == .scanning else { return }
                    self.progress = scanner.progress
                    self.elapsed = Date().timeIntervalSince(started)
                    self.refreshAll()
                }
            }
            let completed = await scanner.run()
            ticker.cancel()
            guard self.scanner === scanner else { return }
            progress = scanner.progress
            elapsed = Date().timeIntervalSince(started)
            phase = completed ? .finished : .stopped
            refreshVolumes()
            if completed, let volume = volumes.first(where: { $0.url.path == scanner.tree.rootPath }) {
                unattributed = volume.used - scanner.tree.entry(FileTree.root).size
            }
            refreshAll()
            if completed { onScanFinished?(scanner.tree, progress.unreadable) }
        }
    }

    // MARK: Navigation

    func zoom(to id: NodeID) {
        guard let tree else { return }
        // Zooming to a file opens the folder that holds it.
        let destination = tree.entry(id).isDirectory ? id : (tree.lineage(of: id).dropFirst().first ?? FileTree.root)
        guard destination != focus else { return }
        focus = destination
        summary = Summary()
        refreshAll()
    }

    func zoomOut() {
        if breadcrumbs.count > 1 { zoom(to: breadcrumbs[breadcrumbs.count - 2].id) }
    }

    func select(_ id: NodeID?) {
        setSelection(id.map { [$0] } ?? [], primary: id)
    }

    /// Adds an item to the selection, or takes it out.
    func toggle(_ id: NodeID) {
        var ids = selectedIDs
        if ids.remove(id) == nil {
            ids.insert(id)
            setSelection(ids, primary: id)
        } else {
            setSelection(ids, primary: ids.first)
        }
    }

    func setSelection(_ ids: Set<NodeID>, primary: NodeID?) {
        lastTrashed = nil
        selectedIDs = ids
        selectedItems = tree.map { tree in tree.topLevel(ids).map(tree.entry) } ?? []
        guard let tree, let id = primary else {
            (selection, selectionPath, selectionLineage) = (nil, "", [])
            return
        }
        selection = tree.entry(id)
        selectionPath = tree.path(of: id)
        selectionLineage = tree.lineage(of: id)
        if quickLookURL != nil { quickLookURL = URL(filePath: selectionPath) }
    }

    func setCanvasSize(_ size: CGSize) {
        guard size != canvasSize else { return }
        canvasSize = size
        refreshLayout()
    }

    // MARK: Derived data, always computed off the main thread

    private func refreshAll() {
        guard let tree else { return }
        breadcrumbs = tree.lineage(of: focus).reversed().map(tree.entry)
        if let selected = selection { selection = tree.entry(selected.id) }
        if !selectedIDs.isEmpty { selectedItems = tree.topLevel(selectedIDs).map(tree.entry) }
        refreshLayout()
        refreshContents()
        // While scanning, let a slow summary finish rather than restarting it.
        if phase != .scanning || summaryTask == nil { refreshSummary() }
    }

    private func refreshLayout() {
        guard let tree else { return }
        let (focus, size) = (focus, canvasSize)
        layoutTask?.cancel()
        layoutTask = Task {
            let cells = await Task.detached(priority: .userInitiated) { Treemap.layout(tree, root: focus, in: size) }.value
            if !Task.isCancelled { self.cells = cells }
        }
    }

    private func refreshContents() {
        guard let tree else { return }
        let focus = focus
        contentsTask?.cancel()
        contentsTask = Task {
            let result = await Task.detached(priority: .userInitiated) { tree.children(of: focus) }.value
            if !Task.isCancelled { (contents, contentsTotal) = result }
        }
    }

    private func refreshSummary() {
        guard let tree else { return }
        let (focus, highlight) = (focus, highlight)
        summaryTask?.cancel()
        summaryTask = Task {
            let started = ContinuousClock.now
            let result = await Task.detached(priority: .userInitiated) { tree.summarize(focus, largestIn: highlight) }.value
            guard !Task.isCancelled else { return }
            summary = result
            if phase == .scanning {
                // Spend at most about a tenth of scan time on live totals.
                try? await Task.sleep(for: (ContinuousClock.now - started) * 9)
            }
            if !Task.isCancelled { summaryTask = nil }
        }
    }

    private func search() {
        searchTask?.cancel()
        let query = searchText.trimmingCharacters(in: .whitespaces)
        guard let tree, !query.isEmpty else {
            searchResults = nil
            return
        }
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            let results = await Task.detached(priority: .userInitiated) { tree.search(query) }.value
            if !Task.isCancelled { searchResults = results }
        }
    }

    // MARK: File actions

    func toggleQuickLook() {
        guard quickLookURL == nil, let selection else {
            quickLookURL = nil
            return
        }
        if FileManager.default.fileExists(atPath: selectionPath) {
            quickLookURL = URL(filePath: selectionPath)
        } else {
            notice = "“\(selection.name)” can't be previewed. It may have been moved or deleted since the scan."
        }
    }

    func revealInFinder() {
        guard selection != nil else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: selectionPath)])
    }

    func copyPath() {
        guard selection != nil else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(selectionPath, forType: .string)
    }

    /// Asks to trash one item, or the whole selection when the item is part of it.
    func requestTrash(including id: NodeID) {
        if !selectedIDs.contains(id) { select(id) }
        requestTrash()
    }

    func requestTrash() {
        guard let tree, !selectedItems.isEmpty else { return }
        guard phase != .scanning else {
            notice = "Wait for the scan to finish, or stop it, before moving items to the Trash."
            return
        }
        var allowed: [(entry: Entry, path: String)] = []
        var skipped: [String] = []
        var reason = ""
        for entry in selectedItems {
            let path = tree.path(of: entry.id)
            let refusal = entry.id == FileTree.root
                ? "This is the folder you scanned. Choose items inside it instead." : TrashPolicy.refusal(for: path)
            if let refusal {
                skipped.append(entry.name)
                reason = refusal
            } else {
                allowed.append((entry, path))
            }
        }
        if allowed.isEmpty {
            notice = skipped.count == 1
                ? "“\(skipped[0])” can't be moved to the Trash from DiskLens. \(reason)"
                : "None of these \(skipped.count) items can be moved to the Trash from DiskLens. \(reason)"
        } else {
            pendingTrash = PendingTrash(items: allowed, skipped: skipped)
        }
    }

    func confirmTrash(_ pending: PendingTrash) {
        guard let tree else { return }
        Task {
            let result = await Trash.move(pending.items.map(\.path))
            // Ignore the result if a different scan replaced this one meanwhile.
            guard self.tree === tree else { return }
            let moved = pending.items.filter { result.moved.contains($0.path) }.map(\.entry)
            let movedIDs = Set(moved.map(\.id))
            movedIDs.forEach(tree.remove)
            func isGone(_ id: NodeID) -> Bool { !movedIDs.isDisjoint(with: tree.lineage(of: id)) }
            while isGone(focus) { focus = tree.lineage(of: focus).dropFirst().first ?? FileTree.root }
            quickLookURL = nil
            setSelection(selectedIDs.filter { !isGone($0) }, primary: nil)
            searchResults?.removeAll { isGone($0.id) }
            if !moved.isEmpty {
                lastTrashed = "Moved \(moved.count == 1 ? "“\(moved[0].name)”" : "\(moved.count.formatted()) items") to the Trash · \(formatBytes(moved.reduce(0) { $0 + $1.size }))"
            }
            notice = result.failureMessage
            refreshAll()
        }
    }
}

/// How files leave the map and Clean: always to the Trash. Only emptying it, in TrashView, is permanent.
enum Trash {
    struct Result: Sendable {
        var moved: Set<String> = []
        var failures: [(name: String, reason: String)] = []

        var failureMessage: String? {
            guard let first = failures.first else { return nil }
            return failures.count == 1
                ? "“\(first.name)” couldn't be moved to the Trash. \(first.reason)"
                : "\(failures.count.formatted()) items couldn't be moved to the Trash. The first was “\(first.name)”: \(first.reason)"
        }
    }

    static func move(_ paths: [String]) async -> Result {
        await Task.detached(priority: .userInitiated) {
            var result = Result()
            for path in paths {
                // Every caller filters these already; this is the last line of defense.
                if let refusal = TrashPolicy.refusal(for: path) {
                    result.failures.append(((path as NSString).lastPathComponent, refusal))
                    continue
                }
                do {
                    try FileManager.default.trashItem(at: URL(filePath: path), resultingItemURL: nil)
                    result.moved.insert(path)
                } catch {
                    result.failures.append(((path as NSString).lastPathComponent, error.localizedDescription))
                }
            }
            return result
        }.value
    }

    /// Apps installed by the App Store or an administrator need permission to remove,
    /// which Finder can ask for and DiskLens can't.
    static func moveApp(_ path: String) async -> Result {
        let result = await move([path])
        guard !result.failures.isEmpty, TrashPolicy.refusal(for: path) == nil else { return result }
        do {
            _ = try await NSWorkspace.shared.recycle([URL(filePath: path)])
            return Result(moved: [path])
        } catch {
            return Result(failures: [((path as NSString).lastPathComponent, error.localizedDescription)])
        }
    }

    @MainActor static func open() {
        NSWorkspace.shared.open(URL.homeDirectory.appending(path: ".Trash"))
    }
}

enum Permissions {
    /// The user's privacy database is readable only with Full Disk Access.
    static var hasFullDiskAccess: Bool {
        let path = NSHomeDirectory() + "/Library/Application Support/com.apple.TCC/TCC.db"
        let fd = open(path, O_RDONLY)
        if fd >= 0 { close(fd) }
        return fd >= 0
    }

    static func openSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
    }
}
