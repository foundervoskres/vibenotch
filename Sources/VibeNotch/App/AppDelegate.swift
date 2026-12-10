import AppKit
import VibeNotchKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let store = SessionStore()
    let system = SystemMonitor()
    let ports = PortsModel()
    let usage = ProcessMonitor()
    let updates = Updates()
    let notch = NotchController()
    let processes = ProcessWatcher()
    lazy var settings = SettingsWindowController(ui: notch.ui, shortcut: shortcut, updates: updates)
    /// ⌃` (or the user's own): opens and closes the panel, with the keyboard in it.
    let shortcut = PanelShortcut()
    var keyboard: PanelKeyboard?
    /// Closes the panel's rows once it has gone (see `panelClosed`).
    private var closedReset: DispatchWorkItem?
    /// The app the user was in when the shortcut gave the panel the keyboard.
    private var previousApp: NSRunningApplication?
    private(set) var menuBar: MenuBarController?
    /// `--demo … --backdrop`: the demo wallpaper over the whole screen, behind VibeNotch's own windows.
    var backdrop: NSWindow?
    private var displayModeObserver: NSKeyValueObservation?
    /// Recent clicks on the lock: ten within 5 s open the gallery (an even number leaves the lock as it was).
    private var lockClicks: [Date] = []

    var server: EventServer?
    var claude: ClaudeSource?
    var codex: CodexSource?
    private var pins: PinsSource?
    private var claudeState: ClaudeChatStateSource?
    private var codexState: CodexChatStateSource?
    private var presence: AppPresence?
    private var tickTimer: Timer?

    /// `--demo <scenario> [expanded|mac|hot|schedule|done|done-open|connected|tour|event|settings]`: made-up chats, metrics and ports (screenshots, checks).
    private let demo: (scenario: String, state: String?)? = {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--demo") else { return nil }
        let rest = args[(i + 1)...].prefix { !$0.hasPrefix("-") }
        return (rest.first ?? "both", rest.dropFirst().first)
    }()

    /// `make qa` (`--qa`, with `VIBENOTCH_ROOT`): VibeNotch drives itself through scenarios in its own
    /// folder, with its own socket and made-up agent files; nothing real is read. Off otherwise.
    let qa = CommandLine.arguments.contains("--qa") && ProcessInfo.processInfo.environment["VIBENOTCH_ROOT"] != nil

    /// The app in front (a seam for `make qa`).
    var frontApp: () -> String? = { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }

    /// The mascot says goodbye: on the user's own Quit the notch closes its eyes, then VibeNotch quits. Not when
    /// asked to quit by another app (a new copy replacing this one, logout: an Apple event), nor in checks or demos.
    private var saidGoodbye = false
    /// When the screens went to sleep (the mascot says hello again only after a real break).
    private var sleptAt: Date?
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard NSAppleEventManager.shared().currentAppleEvent == nil, !qa, demo == nil, !CommandLine.arguments.contains("--gallery"), !saidGoodbye,
              notch.ui.placement == .notch, notch.ui.mode != .island else { return .terminateNow }
        saidGoodbye = true
        if notch.ui.isExpanded { notch.collapse() }
        let goodbye = MascotFace.duration(hello: false, still: notch.ui.reduceMotion)
        notch.present(Island(kind: .info, title: "", duration: goodbye, mascot: .asleep))
        DispatchQueue.main.asyncAfter(deadline: .now() + goodbye + 0.1) { sender.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // `--gallery`: only the window of made-up states; no notch, no sources, no hooks.
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--gallery") {
            if i + 1 < args.count, args[i + 1].hasSuffix(".png") { Gallery.snapshot(to: args[i + 1]) } else { Gallery.show() }
            return
        }
        if !qa && demo == nil { replaceOtherCopies(); HookInstaller.unquarantine(Bundle.main.bundleURL) }
        // A chat waiting for the user is worth a sound by default (in the menu bar it is the only signal).
        if !qa { UserDefaults.standard.register(defaults: [Pref.sounds: true]) }
        VibeNotchPaths.ensureSupportDirectory()
        if !qa { HookInstaller.refreshHelperIfInstalled() }

        let model = AppModel(store: store, system: system, ports: ports, processes: usage, ui: notch.ui, updates: updates)
        keyboard = PanelKeyboard(model: model)
        keyboard?.onClose = { [weak self] restore in self?.closeUnlocked(restoreFocus: restore) }
        keyboard?.start()
        shortcut.onPress = { [weak self] in self?.shortcutPressed() }
        if !qa { shortcut.start() }   // `make qa` presses it itself; the real VibeNotch keeps the key
        model.openSettings = { [weak self] in self?.settings.show() }
        model.togglePinned = { [weak self] in
            guard let self else { return }
            if self.notch.ui.placement == .menubar { self.menuBar?.togglePinned() } else { self.notch.togglePinned() }
            // Unlocked, it is a panel the pointer opened, and those never keep the keyboard.
            if !self.notch.ui.pinned { self.giveBackKeyboard() }
            let now = Date()
            self.lockClicks = self.lockClicks.filter { now.timeIntervalSince($0) < 5 } + [now]
            if self.lockClicks.count >= 10 { self.lockClicks = []; Gallery.open() }
        }

        // Settings come in front of the panel: the notch steps aside, the menu bar's dropdown closes.
        settings.onShow = { [weak self] in
            guard let self else { return }
            if notch.ui.placement == .menubar { menuBar?.close() } else { notch.stepAside() }
        }
        settings.onClose = { [weak self] in
            guard let self else { return }
            if notch.ui.placement == .menubar { if notch.ui.menuPinned { menuBar?.open() } } else { notch.comeBack() }
        }
        // System metrics and ports are only shown in the open panel, so they are sampled only while it is open.
        notch.onExpand = { [weak self] in self?.panelOpened() }
        notch.onCollapse = { [weak self] in self?.panelClosed() }
        model.openIsland = { [weak self] in self?.notch.islandClicked() }
        model.closeIsland = { [weak self] in self?.notch.endIsland() }
        notch.onOpenIsland = { [weak self] island in
            if let key = island.sessionKey, let s = self?.store.session(key) { DeepLink.open(s) }
        }
        notch.install { NotchRootView(model: model) }
        menuBar = MenuBarController(model: model)
        menuBar?.onOpen = { [weak self] in self?.panelOpened() }
        menuBar?.onClose = { [weak self] in self?.panelClosed() }
        model.toggleMac = { [weak self] in
            guard let self else { return }
            withAnimation(self.notch.ui.spring) { self.notch.ui.macOpen.toggle() }
        }
        usage.owners = { [weak self] in self?.store.processOwners ?? [:] }
        system.onSample = { [weak self] in self?.usage.tick() }
        applyPlacement()
        // Where to show: follow the setting live (KVO also sees changes made outside the app).
        displayModeObserver = UserDefaults.standard.observe(\.displayMode, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.applyPlacement() }
        }
        // Lid closed / opened, displays connected: re-decide where to live (notifications, no polling).
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyPlacement() }
        }

        store.orderHold = 2   // the list moves at most every 2 s
        // Every event, whatever app is in front; with the panel open, in its notch (`present`).
        // Its sound plays as it comes on screen, one after another with the queue; in the menu bar (no
        // events there) at once.
        store.onIsland = { [weak self] island in
            guard let self else { return }
            if notch.ui.placement == .notch { notch.present(island) } else { Self.playSound(for: island.kind) }
        }
        notch.onShowIsland = { if $0.mascot == nil { Self.playSound(for: $0.kind) } }   // VibeNotch's own notices are quiet
        DeepLink.onOpen = { [weak self] s in self?.store.markSeen(s) }
        store.onReleasePermission = { [weak self] id in self?.server?.reply(id, "none", final: true) }
        store.onAnswerPermission = { [weak self] id, allow in self?.server?.reply(id, allow ? "allow" : "deny", final: true) }
        store.onResolved = { [weak self] key in self?.notch.dismissIsland(sessionKey: key) }
        // Switching to the agent's app hands the request back to its own dialog at once.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let id = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier else { return }
            MainActor.assumeIsolated { self?.appActivated(id) }
        }
        applyPrivacy()
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyPrivacy() }
        }
        store.onProcessToWatch = { [weak self] pid, key in
            self?.processes.watch(pid: pid) { [weak self] in self?.store.processExited(key: key, pid: pid) }
        }

        if qa {
            startQA()
        } else if let demo {
            startDemo(demo.scenario, state: demo.state)
        } else {
            startSources()
            // A newer VibeNotch: asked now and when the panel opens (at most every few hours).
            updates.enabled = true
            updates.check()
            // The mascot says hello: the notch opens its eyes for a moment, once per launch (before any notice).
            sayHello()
            connectHooks()
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { malloc_zone_pressure_relief(nil, 0) }
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(self, selector: #selector(screensSlept), name: NSWorkspace.screensDidSleepNotification, object: nil)
        ws.addObserver(self, selector: #selector(screensWoke), name: NSWorkspace.screensDidWakeNotification, object: nil)

        let t = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.store.tick()
                malloc_zone_pressure_relief(nil, 0)  // return freed pages to the OS
                Stats.flush()
            }
        }
        t.tolerance = 10
        RunLoop.main.add(t, forMode: .common)
        tickTimer = t
    }

    /// One VibeNotch at a time: the one just launched (an update, another copy) replaces any already running.
    /// Matched by bundle id and by executable, so a copy built under another id is caught too.
    private func replaceOtherCopies() {
        let me = NSRunningApplication.current
        for app in NSWorkspace.shared.runningApplications where app.processIdentifier != me.processIdentifier
            && (app.bundleIdentifier == me.bundleIdentifier || app.executableURL?.lastPathComponent == me.executableURL?.lastPathComponent) {
            app.terminate()
        }
    }

    /// An app came to the front: if it is an agent's, its own dialog takes over its permission requests.
    func appActivated(_ bundleId: String) {
        for agent in AgentInfo.known where AgentInfo.appBundleIds(agent).contains(bundleId) { store.releasePermissions(agent: agent) }
    }

    private func startSources() {
        // What is running decides what is shown (NSWorkspace notifications, no polling).
        presence = AppPresence { [weak self] running in
            guard let self else { return }
            withAnimation(self.notch.ui.spring) { self.store.runningAgents = running }
        }
        presence?.onFront = { [weak self] front in
            guard let self, self.store.frontAgents != front else { return }
            self.store.frontAgents = front
        }
        presence?.reportFront()

        startEventSources()
        pins = PinsSource { [weak self] keys in self?.store.appPinned = keys }
        pins?.start()
        // Read / archived / starred / titles, straight from the agents' apps (read-only).
        claudeState = ClaudeChatStateSource { [weak self] states in self?.store.applyAppStates(states) }
        claudeState?.deliverTasks = { [weak self] tasks in self?.store.scheduledTasks = tasks }
        claudeState?.deliverUnread = { [weak self] ids in self?.store.claudeUnreadIds = ids }
        claudeState?.start()
        codexState = CodexChatStateSource { [weak self] states in self?.store.applyAppStates(states) }
        codexState?.start()
    }

    /// Where events come from: the socket (hooks, scripts), Claude Code's files and Codex's files.
    /// The same for the app and for `make qa`, which feeds them made-up data in its own folder.
    func startEventSources() {
        server = EventServer { [weak self] events in
            DispatchQueue.main.async { self?.receive(events) }
        }
        server?.onReplyGone = { [weak self] id in self?.store.permissionReleased(id) }
        startTaskTracking()
        server?.start()
        claude = ClaudeSource(
            deliver: { [weak self] events, replay in
                DispatchQueue.main.async { self?.store.apply(events, replay: replay, create: false) }
            },
            deliverRegistry: { [weak self] entries, replay in
                DispatchQueue.main.async { self?.store.applyRegistry(entries, replay: replay) }
            })
        claude?.start()
        codex = CodexSource { [weak self] events, replay in
            DispatchQueue.main.async { self?.store.apply(events, replay: replay) }
        }
        codex?.start()
    }

    /// The shortcut is the lock plus opening: open it locked, or close and unlock it. Opened this way,
    /// the panel takes the keyboard (VibeNotch itself does not come to the front).
    func shortcutPressed() {
        let menu = notch.ui.placement == .menubar
        switch PanelShortcut.action(open: notch.ui.isExpanded, locked: notch.ui.pinned) {
        case .closeAndUnlock:
            closeUnlocked(restoreFocus: true)
        case .openAndLock:
            let front = NSWorkspace.shared.frontmostApplication
            if front?.processIdentifier != ProcessInfo.processInfo.processIdentifier { previousApp = front }
            let panel = menu ? menuBar?.openLocked() : notch.openLocked()
            if !qa { panel?.makeKey() }   // `make qa` never takes the keyboard from the user
        }
    }

    /// If the panel has the keyboard, it goes back to the app the user was in (the one in front, if the
    /// panel took it with a click rather than the shortcut).
    private func giveBackKeyboard() {
        if !qa, NSApp.keyWindow is KeyPanel { (previousApp ?? NSWorkspace.shared.frontmostApplication)?.activate() }
        previousApp = nil
    }

    /// Closes and unlocks the panel; `restoreFocus`: if it had the keyboard, back to the app the user was in.
    func closeUnlocked(restoreFocus: Bool) {
        let hadKeyboard = NSApp.keyWindow is KeyPanel
        if notch.ui.placement == .menubar { menuBar?.closeUnlocked() } else { notch.closeUnlocked() }
        if restoreFocus, hadKeyboard, !qa { previousApp?.activate() }
        previousApp = nil
    }

    private func panelOpened() {
        closedReset?.cancel()
        notch.ui.selected = nil
        usage.start()   // first: it follows the system monitor's samples
        system.start()
        ports.start()
        refreshSources()
        updates.check()
    }

    /// Every opening starts with the rows closed. They close once the panel has gone: changed while it fades,
    /// its content would jump. Opened again before that, it is as it was left.
    private func panelClosed() {
        ports.stop()
        system.stop()
        closedReset?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let ui = self.notch.ui
            ui.macOpen = false
            ui.scheduleOpen = false
            ui.earlierOpen = false
            ui.selected = nil
            self.usage.stop()
        }
        closedReset = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: w)
    }

    /// The panel opened: a light check against the apps' own data, in case an event was missed
    /// (metadata and the ends of changed files only; nothing runs while the panel is closed).
    private func refreshSources() {
        claude?.refresh()
        claudeState?.refresh()
        codexState?.refresh()
    }

    /// Socket events. A permission request whose hook waits for an answer is held only while the
    /// answer can come from VibeNotch: the agent's chats are shown (in the notch, or in the menu bar's
    /// list, where the waiting row has the same Deny and Allow) and the agent's app is not in front
    /// (then its own dialog is what the user sees). Otherwise the hook is released at once and decides
    /// nothing: the agent is never kept waiting.
    func receive(_ events: [AgentEvent]) {
        var events = events
        for i in events.indices {
            guard let id = events[i].replyId else { continue }
            if Self.holdsForAnswer(agent: events[i].agent, front: frontApp(), shown: store.isShown(events[i].agent)) {
                server?.reply(id, "hold", final: false)
                // The hook waits at most 60 s; let it go a little earlier so the app's dialog follows cleanly.
                DispatchQueue.main.asyncAfter(deadline: .now() + 55) { [weak self] in
                    guard let self else { return }
                    self.server?.reply(id, "none", final: true)
                    self.store.permissionReleased(id)
                }
            } else {
                server?.reply(id, "none", final: true)
                events[i].replyId = nil
            }
        }
        store.apply(events)
    }

    /// Each event its own system sound, as it shows (in the menu bar too, where it is the only signal):
    /// waits for you — Tink, done — Glass, failed — Basso. Mixed with other audio, never interrupting it.
    static func playSound(for kind: Island.Kind) {
        let name: String
        switch kind {
        case .permission, .question: name = "Tink"
        case .done: name = "Glass"
        case .error: name = "Basso"
        case .info: return
        }
        guard UserDefaults.standard.bool(forKey: Pref.sounds), let s = NSSound(named: name) else { return }
        s.volume = 0.5
        s.play()
    }

    /// A permission request is answered from VibeNotch only while it shows the agent's chats (`shown`)
    /// and the agent's app is not in front; in front, its own dialog is what the user sees.
    static func holdsForAnswer(agent: String, front: String?, shown: Bool) -> Bool {
        shown && !(front.map { AgentInfo.appBundleIds(agent).contains($0) } ?? false)
    }

    /// Hooks are on by default for Claude: connected on first launch, said once in the notch.
    /// Codex needs none: it is read from its own files, and its permissions are given in ChatGPT.
    /// Claude's hooks are what tells VibeNotch that Claude waits for a permission: always connected,
    /// on every launch (Claude may be installed after VibeNotch). No setting; uninstalling VibeNotch
    /// removes them. Said once in the notch, the first time.
    private func connectHooks() {
        guard HookInstaller.isAgentPresent, !HookInstaller.isInstalled() else { return }
        do {
            try HookInstaller.install()
        } catch {
            NSLog("VibeNotch: could not connect hooks for Claude: \(error.localizedDescription)")
            // Without hooks no permission request reaches the notch: say so (once per launch).
            let why = error.localizedDescription
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                self.notch.present(Island(kind: .error, title: String(format: L.t("hooks.failed"), "Claude"), text: why, mascot: .crossed))
            }
            return
        }
        // Said in the notch only: in the menu bar it would be lost, so it waits for the notch.
        guard notch.ui.placement == .notch, !UserDefaults.standard.bool(forKey: Pref.autoHooksDone) else { return }
        UserDefaults.standard.set(true, forKey: Pref.autoHooksDone)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            self.notch.present(Island(kind: .info, title: String(format: L.t("hooks.connected"), "Claude"),
                                      text: L.t("hooks.why"), mascot: .open))
        }
    }

    /// The built-in notch screen if there is one (unless the menu bar is chosen), otherwise the menu bar.
    /// `--display-mode=menubar|notch|auto` overrides the setting for one run.
    private func resolvePlacement() -> NotchUIState.Placement {
        var mode = UserDefaults.standard.string(forKey: Pref.displayMode) ?? "auto"
        if let a = CommandLine.arguments.first(where: { $0.hasPrefix("--display-mode=") }) { mode = String(a.dropFirst("--display-mode=".count)) }
        return mode != "menubar" && NotchController.notchScreen != nil ? .notch : .menubar
    }

    /// Exactly one way of showing is alive at a time: the notch panel or the menu-bar item.
    private func applyPlacement() {
        let p = resolvePlacement()
        notch.setPlacement(p)
        if p == .menubar { menuBar?.activate(); menuBar?.reposition() } else { menuBar?.deactivate() }
    }

    private func applyPrivacy() {
        let hide = UserDefaults.standard.bool(forKey: Pref.hideWhenSharing) && demo == nil && !qa
        notch.applyPrivacy(hide: hide)
        menuBar?.applyPrivacy(hide: hide)
    }

    @objc private func screensSlept() { system.stop(); usage.stop(); ports.stop(); sleptAt = Date() }
    @objc private func screensWoke() {
        if notch.ui.isExpanded { usage.start(); system.start(); ports.start() }
        // The Mac woke up, and so does the mascot: after a real break, not a screen that dimmed for a minute.
        if !qa, demo == nil, let t = sleptAt, Date().timeIntervalSince(t) > 600 { sayHello() }
        sleptAt = nil
    }

    /// The notch opens its eyes, looks around and their glance lands on the chats' dots.
    private func sayHello() {
        notch.present(Island(kind: .info, title: "", duration: MascotFace.duration(hello: true, still: notch.ui.reduceMotion), mascot: .open))
    }
}

extension UserDefaults {
    @objc dynamic var displayMode: String? { string(forKey: Pref.displayMode) }
}
