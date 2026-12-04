import AppKit
import Observation
import VibeNotchKit
import ServiceManagement
import SwiftUI

/// Settings state lives in an @Observable model rather than @State
/// (the @State macro needs Xcode's SwiftUI macro plugin; plain `swift build` with Command Line Tools lacks it).
@MainActor
@Observable
final class SettingsModel {
    var error: String?
    var launchAtLogin = SMAppService.mainApp.status == .enabled
    var sounds: Bool = UserDefaults.standard.bool(forKey: Pref.sounds) {
        didSet { UserDefaults.standard.set(sounds, forKey: Pref.sounds) }
    }
    var hideWhenSharing: Bool = UserDefaults.standard.bool(forKey: Pref.hideWhenSharing) {
        didSet { UserDefaults.standard.set(hideWhenSharing, forKey: Pref.hideWhenSharing) }
    }
    var readLimit: TimeInterval = {
        let v = UserDefaults.standard.double(forKey: Pref.readLimit)
        return v > 0 ? v : SessionStore.defaultReadLimit
    }() {
        didSet { UserDefaults.standard.set(readLimit, forKey: Pref.readLimit) }
    }
    var displayMode: String = UserDefaults.standard.string(forKey: Pref.displayMode) ?? "auto" {
        didSet { UserDefaults.standard.set(displayMode, forKey: Pref.displayMode) }
    }
    let ui: NotchUIState
    let shortcut: PanelShortcut
    let updates: Updates

    init(ui: NotchUIState, shortcut: PanelShortcut, updates: Updates) {
        self.ui = ui
        self.shortcut = shortcut
        self.updates = updates
        reload()
    }

    func reload() {
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func setLaunchAtLogin(_ on: Bool) {
        do { on ? try SMAppService.mainApp.register() : try SMAppService.mainApp.unregister(); error = nil }
        catch { self.error = error.localizedDescription }
        // Turned off in Login Items earlier: macOS wants the user's OK there, so take them to it.
        if on, SMAppService.mainApp.status == .requiresApproval {
            error = nil
            SMAppService.openSystemSettingsLoginItems()
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}

struct SettingsView: View {
    let model: SettingsModel
    static let version = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String).map { "VibeNotch \($0) · " } ?? ""

    var body: some View {
        Form {
            Section(L.t("s.general")) {
                Picker(L.t("s.where"), selection: Binding(get: { model.displayMode }, set: { model.displayMode = $0 })) {
                    Text(L.t("s.where.auto")).tag("auto")
                    Text(L.t("s.where.menubar")).tag("menubar")
                }
                // Liquid Glass needs macOS 26; before it there is only the black look.
                if #available(macOS 26.0, *) {
                    Picker(L.t("s.look"), selection: Binding(get: { model.ui.look }, set: { v in withAnimation(model.ui.spring) { model.ui.look = v } })) {
                        Text(L.t("s.look.classic")).tag(NotchUIState.Look.classic)
                        Text(L.t("s.look.glass")).tag(NotchUIState.Look.glass)
                    }
                }
                Toggle(L.t("s.login"), isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
                if let error = model.error {
                    Text(L.t("s.error") + error).font(.caption).foregroundStyle(Theme.red)
                }
                Toggle(L.t("s.sounds"), isOn: Binding(get: { model.sounds }, set: { model.sounds = $0 }))
                Toggle(L.t("s.hide"), isOn: Binding(get: { model.hideWhenSharing }, set: { model.hideWhenSharing = $0 }))
            }

            // When a finished chat leaves the list: the one rule people ask about, said where they look.
            Section {
                Picker(L.t("s.readLimit"), selection: Binding(get: { model.readLimit }, set: { model.readLimit = $0 })) {
                    ForEach(SessionStore.readLimits, id: \.self) { Text(Fmt.span($0)).tag($0) }
                }
            } header: {
                Text(L.t("s.chats"))
            } footer: {
                Text(L.t("s.readLimit.note")).font(.caption).foregroundStyle(.secondary)
            }

            Section(L.t("s.shortcuts")) {
                ShortcutRow(shortcut: model.shortcut)
            }

            Section {
                HStack(spacing: 10) {
                    HoppingMascot(shy: model.hideWhenSharing)
                    Text(Self.version + L.t("s.about")).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    // A newer VibeNotch, as in the panel.
                    if let v = model.updates.available {
                        if model.updates.updating {
                            Text(L.t("update.updating")).font(.caption).foregroundStyle(.secondary)
                        } else {
                            Button(L.t("update.button") + " " + v) { model.updates.update() }
                        }
                    }
                    Button(L.t("quit")) { NSApp.terminate(nil) }.keyboardShortcut("q")
                }
            }
        }
        .formStyle(.grouped)
        .onExitCommand { NSApp.keyWindow?.close() }
        // The glass look: the groups sit on Liquid Glass, like System Settings; classic: the usual window.
        .scrollContentBackground(.hidden)
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
        .background {
            Group {
                if model.ui.glass { GlassLayer(shape: Rectangle()) } else { Color(nsColor: .windowBackgroundColor) }
            }
            .ignoresSafeArea()
        }
    }
}

/// "Open the panel": the combination as a button — click it, press your own; reset to ⌃`.
/// The keys the open panel understands, in grey underneath.
private struct ShortcutRow: View {
    let shortcut: PanelShortcut

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(L.t("s.shortcut.open"))
                Spacer()
                Button(shortcut.recording ? L.t("s.shortcut.press") : shortcut.shortcut.display) {
                    if shortcut.recording { shortcut.stopRecording() } else { shortcut.startRecording() }
                }
                .frame(minWidth: 70)
                if shortcut.shortcut != .standard {
                    Button { shortcut.reset() } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.plain)
                        .help(String(format: L.t("s.shortcut.reset"), Shortcut.standard.display))
                }
            }
            Text(L.t("s.shortcut.keys")).font(.caption).foregroundStyle(.secondary)
        }
    }
}

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let model: SettingsModel
    /// The notch panel floats above all windows: it steps aside while Settings are open.
    var onShow: (() -> Void)?
    var onClose: (() -> Void)?

    init(ui: NotchUIState, shortcut: PanelShortcut, updates: Updates) {
        model = SettingsModel(ui: ui, shortcut: shortcut, updates: updates)
    }

    func windowWillClose(_ notification: Notification) {
        // Closed while recording a shortcut: the old one works again (and keys are not swallowed).
        if model.shortcut.recording { model.shortcut.stopRecording() }
        onClose?()
    }

    /// Demo screenshots: above the full-screen demo backdrop.
    func float() { window?.level = .floating }

    func show() {
        model.reload()
        onShow?()
        if window == nil {
            let host = NSHostingController(rootView: SettingsView(model: model))
            let w = NSWindow(contentViewController: host)
            w.title = "VibeNotch"
            w.styleMask = [.titled, .closable, .fullSizeContentView]
            // The view paints the whole window, under the title bar too (glass or the usual background).
            w.titlebarAppearsTransparent = true
            w.isOpaque = false
            w.backgroundColor = .clear
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
