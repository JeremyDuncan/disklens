import AppKit
import SwiftUI

@main
struct DiskLensApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel()
    @State private var cleanModel = CleanModel()
    @State private var trashModel = TrashModel()
    @State private var wipeModel = WipeModel()
    @State private var previewKeys = PreviewKeys()
    @State private var index = FolderIndex()
    @State private var duplicatesModel = DuplicatesModel()
    @State private var oldFilesModel = OldFilesModel()
    @State private var projectsModel = ProjectsModel()
    @State private var appsModel = AppsModel()
    @State private var staleModel = StaleModel()
    @State private var leftoversModel = LeftoversModel()
    @State private var privacyModel = PrivacyModel()
    @State private var sensitiveModel = SensitiveModel()
    @State private var protectedModel = ProtectedModel()
    @State private var changesModel = ChangesModel()
    @State private var monitor = SpaceMonitor()
    @State private var handledArguments = false
    @AppStorage(SpaceMonitor.menuBarKey) private var showsMenuBarIcon = true

    var body: some Scene {
        Window("DiskLens", id: "main") {
            ContentView()
                .environment(model)
                .environment(cleanModel)
                .environment(trashModel)
                .environment(wipeModel)
                .environment(index)
                .environment(duplicatesModel)
                .environment(oldFilesModel)
                .environment(projectsModel)
                .environment(appsModel)
                .environment(staleModel)
                .environment(leftoversModel)
                .environment(privacyModel)
                .environment(sensitiveModel)
                .environment(protectedModel)
                .environment(changesModel)
                .onChange(of: protectedModel.paths) {
                    // Lists made earlier may offer something that is now protected.
                    index.refresh()
                    Task {
                        if cleanModel.phase != .idle { await cleanModel.search() }
                        if staleModel.groups != nil { await staleModel.load() }
                    }
                }
                .environment(monitor)
                .frame(minWidth: 960, minHeight: 560)
                .onAppear {
                    previewKeys.start(model)
                    monitor.start()
                    model.onScanFinished = { tree, unreadable in Task { await changesModel.record(tree, unreadable: unreadable) } }
                }
                .task {
                    // `DiskLens --scan <folder>` starts scanning at launch.
                    guard !handledArguments else { return }
                    handledArguments = true
                    let arguments = CommandLine.arguments
                    if let flag = arguments.firstIndex(of: "--scan"), flag + 1 < arguments.count {
                        model.scan(URL(filePath: arguments[flag + 1]))
                    }
                }
        }
        .defaultSize(width: 1280, height: 800)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Scan Folder…") { model.chooseFolder() }.keyboardShortcut("o")
                Button("Rescan") { model.rescan() }.keyboardShortcut("r").disabled(!model.hasScan)
            }
            CommandMenu("Tools") {
                ForEach(Screen.cleanup + Screen.privacyTools + Screen.tools, id: \.self) { screen in
                    Button(screen.title) { model.screen = screen }
                }
            }
            CommandMenu("Item") {
                Button("Enclosing Folder") { model.zoomOut() }
                    .keyboardShortcut(.upArrow).disabled(model.breadcrumbs.count < 2)
                Divider()
                Group {
                    Button("Quick Look") { model.toggleQuickLook() }.keyboardShortcut("y")
                    Button("Reveal in Finder") { model.revealInFinder() }.keyboardShortcut("r", modifiers: [.command, .shift])
                    Button("Copy Path") { model.copyPath() }.keyboardShortcut("c", modifiers: [.command, .option])
                    Divider()
                    Button("Move to Trash…") { trashShortcut() }.keyboardShortcut(.delete)
                }
                .disabled(model.selectedItems.isEmpty || model.screen != .map)
            }
        }

        MenuBarExtra(isInserted: $showsMenuBarIcon) {
            MenuBarContent(monitor: monitor, model: model)
        } label: {
            HStack {
                Image(systemName: monitor.isLow ? "externaldrive.badge.exclamationmark" : "internaldrive")
                Text(formatBytes(monitor.free))
            }
            .accessibilityLabel("\(formatBytes(monitor.free)) free")
        }
    }

    /// While typing in the search field, ⌘⌫ should edit text as usual.
    private func trashShortcut() {
        if let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.isEditable {
            editor.deleteToBeginningOfLine(nil)
        } else {
            model.requestTrash()
        }
    }
}

private final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
