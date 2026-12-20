import DiskLensCore
import SwiftUI

@MainActor @Observable
final class WipeModel {
    private(set) var isRunning = false
    private(set) var progress = WipeProgress()
    private(set) var message: (text: String, succeeded: Bool)?
    private(set) var isEncrypted: Bool?
    private(set) var snapshots: Int?
    private(set) var started = Date()
    private var wiper: FreeSpaceWiper?

    /// Writable folder on the disk, or nil when it can't be wiped.
    static func workFolder(on volume: Volume) -> String? {
        let path = volume.url.path == "/" ? NSTemporaryDirectory() : volume.url.path
        return Darwin.access(path, W_OK) == 0 ? path : nil
    }

    func loadFacts() async {
        let facts = await Task.detached { () -> (String, String) in
            (Self.output("/usr/bin/fdesetup", ["status"]), Self.output("/usr/bin/tmutil", ["listlocalsnapshots", "/"]))
        }.value
        isEncrypted = facts.0.contains("FileVault is On") ? true : facts.0.contains("FileVault is Off") ? false : nil
        snapshots = facts.1.isEmpty ? nil : facts.1.split(separator: "\n").filter { $0.contains("com.apple.") }.count
    }

    func stop() { wiper?.cancel() }

    func wipe(_ volume: Volume) async {
        guard !isRunning, let folder = Self.workFolder(on: volume) else { return }
        let reserve = FreeSpaceWiper.standardReserve(total: volume.total)
        let wiper = FreeSpaceWiper(directory: folder, reserve: reserve, finalReserve: reserve / 10)
        self.wiper = wiper
        (isRunning, progress, message, started) = (true, WipeProgress(), nil, Date())
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Wiping free space")
        let ticker = Task {
            while !Task.isCancelled {
                progress = wiper.progress
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
        do {
            let outcome = try await wiper.run()
            let written = formatBytes(wiper.progress.written)
            message = outcome == .finished
                ? ("Overwrote \(written) of free space on \(volume.name). The space is free again.", true)
                : ("Stopped after overwriting \(written). The space is free again.", false)
        } catch {
            message = ("The wipe stopped early. \(error.localizedDescription) The space is free again.", false)
        }
        ticker.cancel()
        ProcessInfo.processInfo.endActivity(activity)
        self.wiper = nil
        isRunning = false
    }

    private nonisolated static func output(_ tool: String, _ arguments: [String]) -> String {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(filePath: tool)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return "" }
        return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    }
}

struct WipeView: View {
    @Environment(AppModel.self) private var app
    @Environment(WipeModel.self) private var model
    @State private var target: URL?
    @State private var isConfirming = false

    private var volumes: [Volume] { app.volumes.filter { WipeModel.workFolder(on: $0) != nil } }
    private var volume: Volume? { volumes.first { $0.url == target } ?? volumes.first }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Overwrite deleted files").font(.title2.weight(.semibold))
                    Text("Fills free space with random data, then releases it, so deleted files are much harder to recover. Your existing files aren't touched. Empty the Trash first, because files in it aren't deleted yet.")
                        .foregroundStyle(.secondary)
                }
                if let volume { controls(volume) } else { Text("No writable disk found.") }
                if let message = model.message {
                    Label(message.text, systemImage: message.succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(message.succeeded ? .green : .orange)
                }
                Divider()
                VStack(alignment: .leading, spacing: 12) {
                    Text("What this can and can't do").font(.headline)
                    if let encrypted = model.isEncrypted {
                        fact(encrypted ? "lock.fill" : "lock.open", encrypted ? "FileVault is on" : "FileVault is off",
                             encrypted ? "Your startup disk is encrypted with your password. This protects deleted files better than any wipe."
                                       : "Turn it on in System Settings > Privacy & Security. It protects deleted files better than any wipe.")
                    }
                    if let count = model.snapshots, count > 0 {
                        fact("clock.arrow.circlepath", "\(count) local snapshots",
                             "Time Machine snapshots can still hold files you deleted. A wipe doesn't overwrite them.")
                    }
                    fact("memorychip", "SSDs can't be wiped with certainty",
                         "They keep spare areas that no app can reach. One pass is enough, and repeating it only adds wear.")
                    fact("externaldrive", "Some traces remain",
                         "macOS holds back a little space that no app can overwrite. Old file names and copies in backups aren't affected either.")
                }
            }
            .frame(maxWidth: 640, alignment: .leading)
            .padding(28)
            .frame(maxWidth: .infinity)
        }
        .task {
            if !model.isRunning { app.refreshVolumes() }
            await model.loadFacts()
        }
        .alert("Wipe free space on \(volume?.name ?? "")?", isPresented: $isConfirming) {
            Button("Wipe Free Space", role: .destructive) {
                guard let volume else { return }
                Task {
                    await model.wipe(volume)
                    app.refreshVolumes()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Deleted files on this disk can't be brought back with recovery software afterward, in most cases.\n\nThe disk will be almost full until this finishes, and completely full for a moment at the end. Save your work and avoid large downloads. macOS may remove local snapshots and offload iCloud files to make room.")
        }
    }

    @ViewBuilder private func controls(_ volume: Volume) -> some View {
        if model.isRunning {
            let progress = model.progress
            let total = progress.written + progress.remaining
            VStack(alignment: .leading, spacing: 8) {
                ProgressView(value: Double(progress.written), total: Double(max(total, 1)))
                HStack {
                    Text(progress.isFlushing ? "Finishing…" : "\(formatBytes(progress.written)) of \(formatBytes(total))\(timeLeft(progress))")
                        .monospacedDigit().foregroundStyle(.secondary)
                    Spacer()
                    Button("Stop") { model.stop() }
                }
            }
        } else {
            HStack(spacing: 14) {
                Picker("Disk", selection: Binding { volume.url } set: { target = $0 }) {
                    ForEach(volumes) { Text($0.name).tag($0.url) }
                }
                .fixedSize()
                Text("\(formatBytes(volume.free)) free").monospacedDigit().foregroundStyle(.secondary)
                Spacer()
                Button("Wipe Free Space…", systemImage: "eraser") { isConfirming = true }
                    .buttonStyle(.borderedProminent).tint(.red)
            }
        }
    }

    private func timeLeft(_ progress: WipeProgress) -> String {
        let elapsed = Date().timeIntervalSince(model.started)
        guard elapsed > 3, progress.written > 0 else { return "" }
        let seconds = elapsed * Double(progress.remaining) / Double(progress.written)
        return " · about \(Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide, maximumUnitCount: 1))) left"
    }

    private func fact(_ icon: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).frame(width: 22).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium)
                Text(detail).foregroundStyle(.secondary)
            }
        }
    }
}
