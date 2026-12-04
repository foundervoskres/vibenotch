import AppKit

/// The panel locked open has the keyboard when it is the key window (opened with the shortcut, or
/// clicked): ↑↓ choose a chat, Return opens it (and the panel closes), Esc closes and unlocks it.
/// Only VibeNotch's own panel is listened to — no keyboard monitoring of other apps.
@MainActor
final class PanelKeyboard {
    private let model: AppModel
    private var monitor: Any?
    /// Close and unlock the panel; `true`: give the keyboard back to the app the user was in.
    var onClose: (_ restoreFocus: Bool) -> Void = { _ in }
    /// Opens a chat in its app (a seam for tests).
    var open: (AgentSession) -> Void = { DeepLink.open($0) }

    init(model: AppModel) { self.model = model }

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            // Only a Bool leaves the main-actor block (an NSEvent is not Sendable).
            let used = MainActor.assumeIsolated {
                guard let self, e.window is KeyPanel, self.model.ui.isExpanded, self.model.ui.pinned else { return false }
                return self.handle(e) == nil
            }
            return used ? nil : e
        }
    }

    func handle(_ e: NSEvent) -> NSEvent? {
        switch e.keyCode {
        case 125, 126:   // ↓ ↑
            let keys = model.store.selectableKeys + (model.ui.earlierOpen ? model.store.earlier.map(\.session.key) : [])
            let next = SessionStore.step(keys, from: model.ui.selected, down: e.keyCode == 125)
            if next != model.ui.selected { model.ui.selected = next }
            return nil
        case 36, 76:     // Return, Enter: the user goes to the chat
            guard let key = model.ui.selected, let s = model.store.session(key) else { return nil }
            onClose(false)
            open(s)
            return nil
        case 53:         // Esc
            onClose(true)
            return nil
        default:
            return e
        }
    }
}
