import AppKit
import DiskLensCore
import ServiceManagement
import SwiftUI
import UserNotifications

@MainActor @Observable
final class SpaceMonitor {
    static let menuBarKey = "showsMenuBarIcon"

    private(set) var free: Int64 = 0
    private(set) var total: Int64 = 0
    private(set) var problem: String?
    private(set) var opensAtLogin = SMAppService.mainApp.status == .enabled
    var alertsEnabled = UserDefaults.standard.bool(forKey: "alertsEnabled") {
        didSet {
            UserDefaults.standard.set(alertsEnabled, forKey: "alertsEnabled")
            if alertsEnabled, !oldValue { Task { await requestPermission() } }
        }
    }
    var thresholdGB = UserDefaults.standard.object(forKey: "thresholdGB") as? Int ?? 50 {
        didSet {
            UserDefaults.standard.set(thresholdGB, forKey: "thresholdGB")
            lastAlert = nil
            check()
        }
    }
    private var lastAlert = UserDefaults.standard.object(forKey: "lastSpaceAlert") as? Date {
        didSet { UserDefaults.standard.set(lastAlert, forKey: "lastSpaceAlert") }
    }
    private var timer: Timer?

    var isLow: Bool { free < Int64(thresholdGB) * 1_000_000_000 }

    func start() {
        guard timer == nil else { return }
        check()
        timer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { _ in
            Task { @MainActor in self.check() }
        }
    }

    func check() {
        guard let volume = Volume.mounted().first(where: { $0.url.path == "/" }) else { return }
        (free, total) = (volume.free, volume.total)
        let threshold = Int64(thresholdGB) * 1_000_000_000
        if !isLow {
            if lastAlert != nil { lastAlert = nil }
        } else if alertsEnabled, LowSpacePolicy.shouldAlert(free: free, threshold: threshold, lastAlert: lastAlert) {
            lastAlert = .now
            let content = UNMutableNotificationContent()
            content.title = "Your disk is getting full"
            content.body = "\(formatBytes(free)) left on \(volume.name). Open DiskLens to free up space."
            content.sound = .default
            notifications?.add(UNNotificationRequest(identifier: "low-space", content: content, trigger: nil))
        }
    }

    /// Nil outside an app bundle, where asking for the notification center crashes.
    private var notifications: UNUserNotificationCenter? {
        Bundle.main.bundleIdentifier == nil ? nil : .current()
    }

    private func requestPermission() async {
        let granted = (try? await notifications?.requestAuthorization(options: [.alert, .sound])) ?? false
        problem = granted ? nil : "macOS is blocking notifications. Allow DiskLens in System Settings > Notifications."
        if granted { check() }
    }

    func setOpensAtLogin(_ isOn: Bool) {
        do {
            if isOn { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            problem = nil
        } catch {
            problem = "Couldn't change the login setting. Move DiskLens to your Applications folder and try again."
        }
        opensAtLogin = SMAppService.mainApp.status == .enabled
    }
}

struct SpaceMonitorView: View {
    @Environment(SpaceMonitor.self) private var monitor
    @AppStorage(SpaceMonitor.menuBarKey) private var showsMenuBarIcon = true

    var body: some View {
        @Bindable var monitor = monitor
        Form {
            Section {
                LabeledContent("Free now", value: "\(formatBytes(monitor.free)) of \(formatBytes(monitor.total))")
                Toggle("Show free space in the menu bar", isOn: $showsMenuBarIcon)
                Toggle("Notify me when space runs low", isOn: $monitor.alertsEnabled)
                Picker("Low means less than", selection: $monitor.thresholdGB) {
                    ForEach([10, 25, 50, 100, 200], id: \.self) { Text("\($0) GB").tag($0) }
                }
                Toggle("Open DiskLens at login", isOn: Binding { monitor.opensAtLogin } set: { monitor.setOpensAtLogin($0) })
            } header: {
                Text("Low Space Alert").font(.title2.weight(.semibold))
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("DiskLens checks every five minutes while it's running, and alerts at most once a day. With the menu bar item on, it keeps running after you close the window.")
                        .foregroundStyle(.secondary)
                    if let problem = monitor.problem { Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                }
            }
        }
        .formStyle(.grouped)
    }
}

struct MenuBarContent: View {
    @Environment(\.openWindow) private var openWindow
    let monitor: SpaceMonitor
    let model: AppModel

    var body: some View {
        Text("\(formatBytes(monitor.free)) free of \(formatBytes(monitor.total))")
        Divider()
        Button("Open DiskLens") { open() }
        Button("Clean…") { model.screen = .clean; open() }
        Button("What Changed…") { model.screen = .changes; open() }
        Divider()
        Button("Quit DiskLens") { NSApp.terminate(nil) }
    }

    private func open() {
        openWindow(id: "main")
        NSApp.activate()
    }
}
