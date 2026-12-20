import AppKit
import Quartz

/// Finder-style preview keys: Space opens and closes Quick Look for the selected
/// item wherever it was selected, and ↑/↓ step through the list while it is open.
@MainActor
final class PreviewKeys {
    private var monitor: Any?

    func start(_ model: AppModel) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated { Self.handle(event, model) } ? nil : event
        }
    }

    /// Returns true when the key was used.
    private static func handle(_ event: NSEvent, _ model: AppModel) -> Bool {
        guard model.screen == .map, event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]) else { return false }
        let (space, down, up): (UInt16, UInt16, UInt16) = (49, 125, 126)

        if event.window is QLPreviewPanel {
            // The panel closes itself on Space. Arrow keys belong to the list behind it.
            guard event.keyCode == down || event.keyCode == up,
                  let table = NSApp.mainWindow?.firstResponder as? NSTableView else { return false }
            table.keyDown(with: event)
            return true
        }

        guard event.keyCode == space, let window = event.window, window.attachedSheet == nil, !(window is NSPanel) else { return false }
        if let editor = window.firstResponder as? NSTextView, editor.isEditable { return false }
        guard model.selection != nil else { return false }
        if !event.isARepeat { model.toggleQuickLook() }
        return true
    }
}
