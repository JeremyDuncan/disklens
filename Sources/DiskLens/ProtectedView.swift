import AppKit
import DiskLensCore
import SwiftUI

@MainActor @Observable
final class ProtectedModel {
    private static let key = "protectedPaths"
    private(set) var paths: [String]

    init() {
        paths = UserDefaults.standard.stringArray(forKey: Self.key) ?? []
        ProtectedPaths.shared.set(paths)
    }

    func add(_ urls: [URL]) {
        save(Set(paths).union(urls.map { $0.path(percentEncoded: false) }.map { $0.count > 1 && $0.hasSuffix("/") ? String($0.dropLast()) : $0 }))
    }
    func remove(_ path: String) { save(Set(paths).subtracting([path])) }

    private func save(_ new: Set<String>) {
        paths = new.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        UserDefaults.standard.set(paths, forKey: Self.key)
        ProtectedPaths.shared.set(paths)
    }

    func choose() {
        let panel = NSOpenPanel()
        (panel.canChooseDirectories, panel.canChooseFiles, panel.allowsMultipleSelection) = (true, true, true)
        panel.prompt = "Protect"
        panel.message = "Choose files or folders DiskLens must never remove"
        if panel.runModal() == .OK { add(panel.urls) }
    }
}

struct ProtectedView: View {
    @Environment(ProtectedModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Protected").font(.title2.weight(.semibold))
                    Text("DiskLens won't list these in its cleanup tools or move them to the Trash, including everything inside them.")
                        .foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                Button("Add…", systemImage: "plus") { model.choose() }
            }
            .padding(16)
            Divider()
            if model.paths.isEmpty {
                ContentUnavailableView("Nothing protected yet", systemImage: "lock.shield",
                                       description: Text("Add folders you never want to lose, or drag them here from Finder."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(model.paths, id: \.self) { path in
                    HStack(spacing: 10) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().frame(width: 24, height: 24)
                        VStack(alignment: .leading, spacing: 1) {
                            Text((path as NSString).lastPathComponent)
                            Text(FileManager.default.fileExists(atPath: path) ? path : "\(path) · not found right now")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        Button("Stop Protecting", systemImage: "minus.circle") { model.remove(path) }
                            .labelStyle(.iconOnly).buttonStyle(.borderless).help("Stop protecting")
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            model.add(files)
            return !files.isEmpty
        }
    }
}
