import AppKit
import Carbon.HIToolbox
import Observation

/// The panel's shortcut, registered with Carbon's `RegisterEventHotKey`: no permission, no keyboard
/// monitoring — the system tells VibeNotch only about this one combination.
@MainActor
@Observable
final class PanelShortcut {
    private(set) var shortcut = Shortcut.load()
    /// Settings: waiting for the new combination.
    private(set) var recording = false

    @ObservationIgnored var onPress: () -> Void = {}

    /// The shortcut is the lock plus opening: on screen locked — close and unlock it; anything else
    /// (closed, opened by the pointer, a lock left from before with the panel out of the way) — open it locked.
    enum Action: Equatable { case openAndLock, closeAndUnlock }
    nonisolated static func action(open: Bool, locked: Bool) -> Action {
        open && locked ? .closeAndUnlock : .openAndLock
    }
    @ObservationIgnored private var ref: EventHotKeyRef?
    @ObservationIgnored private var handler: EventHandlerRef?
    @ObservationIgnored private var recorder: Any?

    func start() {
        guard handler == nil else { apply(); return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let me = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, _, data in
            guard let data else { return noErr }
            let me = Unmanaged<PanelShortcut>.fromOpaque(data).takeUnretainedValue()
            DispatchQueue.main.async { me.onPress() }
            return noErr
        }, 1, &spec, me, &handler)
        apply()
    }

    /// (Re)registers the current combination; nothing while recording a new one.
    func apply() {
        if let ref { UnregisterEventHotKey(ref) }
        ref = recording ? nil : Self.carbonRegister(shortcut)
    }

    func set(_ s: Shortcut) {
        shortcut = s
        s.save()
        stopRecording()
    }

    func reset() { set(.standard) }

    /// The next combination pressed (in the Settings window) becomes the shortcut; Esc cancels.
    func startRecording() {
        guard !recording else { return }
        recording = true
        apply()
        recorder = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            // Only a Bool leaves the main-actor block (an NSEvent is not Sendable).
            let used = MainActor.assumeIsolated {
                guard let self else { return false }
                if e.keyCode == 53 { self.stopRecording(); return true }
                if let s = Shortcut(keyCode: e.keyCode, pressed: e.modifierFlags) { self.set(s) }
                return true
            }
            return used ? nil : e
        }
    }

    func stopRecording() {
        if let recorder { NSEvent.removeMonitor(recorder) }
        recorder = nil
        recording = false
        apply()
    }

    private static func carbonRegister(_ s: Shortcut) -> EventHotKeyRef? {
        var mods: UInt32 = 0
        if s.modifiers.contains(.control) { mods |= UInt32(controlKey) }
        if s.modifiers.contains(.option) { mods |= UInt32(optionKey) }
        if s.modifiers.contains(.shift) { mods |= UInt32(shiftKey) }
        if s.modifiers.contains(.command) { mods |= UInt32(cmdKey) }
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: OSType(0x564E_4F54), id: 1)   // 'VNOT'
        let status = RegisterEventHotKey(UInt32(s.keyCode), mods, id, GetApplicationEventTarget(), 0, &ref)
        return status == noErr ? ref : nil
    }
}
