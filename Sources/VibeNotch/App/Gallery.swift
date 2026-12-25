import AppKit
import SwiftUI
import VibeNotchKit

/// `VibeNotch --gallery` (`make gallery`, or ten clicks on the panel's lock): one window with the main states of the notch, its events and
/// the open panel, drawn by the real views from the `--demo` scenarios, and live: hover, open, hide, answer,
/// read. Nothing real is read and nothing leaves the window (a chat is never opened in its app). The look
/// and the language are the current ones (Settings, the system language).
@MainActor
enum Gallery {
    struct Sample: Identifiable {
        let id: String
        let model: AppModel
        /// What it shows at rest; under the pointer a closed notch or an event opens into the panel.
        let base: NotchUIState.Mode
    }
    struct Section: Identifiable { let id: String; let samples: [Sample] }

    private static var window: NSWindow?
    /// Every sample's store: a click on a chat reads it in its own sample.
    private static var stores: [SessionStore] = []

    /// From the running VibeNotch (ten clicks on the lock): the gallery in a process of its own, so the
    /// made-up chats never mix with the real ones; closing it quits only that process.
    static func open() {
        let c = NSWorkspace.OpenConfiguration()
        c.createsNewApplicationInstance = true
        c.arguments = ["--gallery"]
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: c)
    }

    static func show() {
        NSApp.setActivationPolicy(.regular)
        // Live, but nothing leaves the window: a click on a chat reads it here instead of opening the app.
        DeepLink.opensApps = false
        DeepLink.onOpen = { s in stores.first { $0.sessions[s.key] === s }?.markSeen(s) }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 900),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        w.title = "VibeNotch — " + t("gallery", "галерея")
        // AppKit scrolls it: inside a SwiftUI ScrollView the glass buttons lose their glyphs.
        let host = NSHostingView(rootView: GalleryContent(sections: sections(), still: false).background(DemoBackdrop()))
        host.translatesAutoresizingMaskIntoConstraints = false
        // A flipped document: when the content grows it grows downwards, the top stays put.
        let doc = FlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(host)
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.documentView = doc
        NSLayoutConstraint.activate([
            host.topAnchor.constraint(equalTo: doc.topAnchor),
            host.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
            host.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            doc.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            doc.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
        ])
        w.contentView = scroll
        w.appearance = NSAppearance(named: .darkAqua)
        w.isReleasedWhenClosed = false
        w.contentMinSize = NSSize(width: 1340, height: 400)
        w.center()
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
            MainActor.assumeIsolated { NSApp.terminate(nil) }
        }
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        window = w
    }

    /// `--gallery <file.png>`: the whole gallery drawn into a picture, then quit (works with the screen
    /// locked). Liquid Glass is drawn by the window server and cannot be in it: pass `-look classic`.
    static func snapshot(to path: String) {
        let host = NSHostingView(rootView: GalleryContent(sections: sections(), still: true).frame(width: 1400).background(DemoBackdrop()))
        // On a screen (one off every screen gets no display passes, and its views stay half laid out), unseen.
        let w = NSWindow(contentRect: NSRect(x: NSScreen.main?.frame.minX ?? 0, y: 0, width: 1400, height: 900), styleMask: [.borderless],
                         backing: .buffered, defer: false)
        w.alphaValue = 0
        w.ignoresMouseEvents = true
        w.contentView = host
        w.orderFrontRegardless()
        // The panels measure their height once shown: fit the window until nothing grows, then draw.
        func fit(_ pass: Int) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                let size = host.fittingSize
                if size != host.frame.size, pass < 5 { w.setContentSize(size); fit(pass + 1); return }
                if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                }
                NSApp.terminate(nil)
            }
        }
        fit(0)
    }

    private static func t(_ en: String, _ ru: String) -> String { L.isRussian ? ru : en }

    static func sections() -> [Section] {
        let now = Date()
        func done(_ store: SessionStore) {
            var e = AgentEvent(agent: "codex", session: "x1", kind: .turnEnd, ts: now)
            e.message = "Push notifications now arrive on the lock screen; all tests pass."
            store.apply(e)
        }
        func failed(_ store: SessionStore) {
            var e = AgentEvent(agent: "claude-code", session: "c1", kind: .turnError, ts: now)
            e.message = "Tests failed: 3 of 120"
            store.apply(e)
        }
        return [
            Section(id: t("Closed notch", "Закрытая чёлка"), samples: [
                sample(t("One provider", "Один провайдер"), "claude") { store, _ in store.runningAgents = ["claude-code"] },
                sample(t("One provider, two apps running", "Один провайдер, запущено два приложения"), "claude") { _, _ in },
                sample(t("Two providers", "Два провайдера"), "both") { _, _ in },
                sample(t("Claude in front", "Claude впереди"), "open") { _, _ in },
                sample(t("Many chats: the dots that fit", "Много чатов: сколько точек влезает"), "many") { store, _ in
                    for i in 0..<5 {
                        var e = AgentEvent(agent: "claude-code", session: "m\(i)", kind: .turnStart, ts: now, cwd: "/tmp/p\(i)")
                        e.title = "Chat \(i)"
                        store.apply(e, replay: true)
                    }
                },
            ]),
            Section(id: t("Events", "Уведомления"), samples: [
                sample(t("Done", "Готово"), "both") { store, ui in done(store); ui.mode = .island },
                sample(t("Permission, answered here", "Разрешение, ответ прямо тут"), "permission") { _, ui in ui.mode = .island },
                sample(t("Question", "Вопрос"), "question") { _, ui in ui.mode = .island },
                sample(t("Error", "Ошибка"), "claude") { store, ui in failed(store); ui.mode = .island },
                // The mascot's hello (launch) and goodbye (quit): only its eyes under the notch.
                sample(t("Hello: the mascot opens its eyes", "Привет: маскот открывает глаза"), nil) { store, ui in
                    store.onIsland?(Island(kind: .info, title: "", mascot: .open)); ui.mode = .island
                },
                sample(t("Goodbye: the mascot closes its eyes", "Пока: маскот закрывает глаза"), nil) { store, ui in
                    store.onIsland?(Island(kind: .info, title: "", mascot: .asleep)); ui.mode = .island
                },
                // VibeNotch's own notices: the mascot before the title.
                sample(t("Claude connected", "Claude подключён"), nil) { store, ui in
                    store.onIsland?(Island(kind: .info, title: String(format: L.t("hooks.connected"), "Claude"), text: L.t("hooks.why"), mascot: .open))
                    ui.mode = .island
                },
                sample(t("Couldn't connect Claude", "Не удалось подключить Claude"), nil) { store, ui in
                    store.onIsland?(Island(kind: .error, title: String(format: L.t("hooks.failed"), "Claude"), text: "settings.json is read-only", mascot: .crossed))
                    ui.mode = .island
                },
            ]),
            Section(id: t("Open panel", "Открытая панель"), samples: [
                sample(t("Every status: waits, failed, done, working, read", "Все статусы: ждёт, ошибка, готово, работает, прочитано"), "both") { store, ui in
                    failed(store)
                    done(store)
                    if let s = store.session("claude-code:c3") { store.markSeen(s) }
                    ui.mode = .expanded
                },
                sample(t("Plan, background command, sub-chat, question", "План, фоновая команда, вложенный чат, вопрос"), "readme") { _, ui in
                    ui.mode = .expanded
                },
                sample(t("Claude in front", "Claude впереди"), "open") { _, ui in ui.mode = .expanded },
                sample(t("Opened: plan, commands, sub-chat", "Раскрыто: план, команды, вложенный чат"), "readme") { store, ui in
                    // Opened here only: the user's own opened chats on disk stay as they were.
                    let kept = UserDefaults.standard.object(forKey: Pref.expandedParents)
                    store.expandedParents.formUnion(["claude-code:r1", "claude-code:r4"])
                    UserDefaults.standard.set(kept, forKey: Pref.expandedParents)
                    ui.mode = .expanded
                },
                sample(t("An event in the open panel", "Уведомление в открытой панели"), "readme") { store, ui in
                    ui.mode = .expanded
                    var p = AgentEvent(agent: "codex", session: "r3", kind: .permissionRequest, ts: now)
                    p.tool = .init(name: "Bash", summary: "Bash: npm run migrate")
                    p.message = p.tool?.summary
                    p.detail = "npm run migrate -- --env staging"
                    store.apply(p)
                    ui.panelEvent = true
                },
                sample(t("Scheduled tasks, one opened to its runs", "Задачи по расписанию, одна раскрыта до запусков"), "scheduled") { _, ui in
                    ui.mode = .expanded
                    ui.scheduleOpen = true
                    ui.openTasks = ["release-check"]
                },
                sample(t("The Mac", "Mac"), "claude") { _, ui in
                    ui.mode = .expanded
                    ui.macOpen = true
                },
                sample(t("Memory low", "Памяти мало"), "claude", memoryLow: true) { _, ui in ui.mode = .expanded },
                sample(t("A newer VibeNotch is out", "Вышла новая VibeNotch"), "claude", update: "0.1.2") { _, ui in ui.mode = .expanded },
                sample(t("No chats", "Нет чатов"), nil) { _, ui in ui.mode = .expanded },
                sample(t("Earlier: the chats that left the list", "Ранее: чаты, ушедшие из списка"), "earlier") { _, ui in
                    ui.mode = .expanded
                    ui.earlierOpen = true
                },
                sample(t("Everything at once, Earlier and the schedule open", "Всё сразу, открыты Ранее и расписание"), "stress") { _, ui in
                    ui.mode = .expanded
                    ui.earlierOpen = true
                    ui.scheduleOpen = true
                },
                sample(t("Only earlier chats, closed", "Только прежние чаты, закрыто"), "earlier-only") { _, ui in ui.mode = .expanded },
                sample(t("Everything at once, the schedule open", "Всё сразу, открыто расписание"), "stress") { _, ui in
                    ui.mode = .expanded
                    ui.scheduleOpen = true
                },
                sample(t("Everything at once, the Mac open", "Всё сразу, открыт Mac"), "stress") { _, ui in
                    ui.mode = .expanded
                    ui.macOpen = true
                },
            ]),
        ]
    }

    /// A clock 2 s in and standing still, so the close button's ring shows a part used.
    private static func still(_ c: IslandClock) -> IslandClock {
        var c = c
        c.start(at: Date().addingTimeInterval(-2))
        c.stop(at: Date())
        return c
    }

    /// A demo scenario in a store of its own; `setup` then puts it in the state shown. An event the
    /// scenario or `setup` raises is the one shown, as it would be.
    private static func sample(_ name: String, _ scenario: String?, memoryLow: Bool = false, update: String? = nil,
                               _ setup: (SessionStore, NotchUIState) -> Void) -> Sample {
        let store = SessionStore(), ui = NotchUIState()
        let system = SystemMonitor(), ports = PortsModel(), usage = ProcessMonitor()
        system.showDemoValues(memoryLow: memoryLow)
        ports.showDemoPorts()
        usage.showDemo()
        store.onIsland = { i in
            ui.island = i
            ui.islandClock = still(IslandClock(total: i.duration))
        }
        if let scenario { Demo.run(scenario, store: store, ui: ui) } else { store.runningAgents = ["claude-code", "codex"] }
        // Hidden here in an earlier run: shown again (only these made-up chats leave the list kept on disk).
        if store.hidden.keys.contains(where: { store.sessions[$0] != nil }) { store.hidden = store.hidden.filter { store.sessions[$0.key] == nil } }
        if store.removed.keys.contains(where: { store.sessions[$0] != nil }) { store.removed = store.removed.filter { store.sessions[$0.key] == nil } }
        if store.kept.keys.contains(where: { store.sessions[$0] != nil }) { store.kept = store.kept.filter { store.sessions[$0.key] == nil } }
        setup(store, ui)
        stores.append(store)
        let model = AppModel(store: store, system: system, ports: ports, processes: usage, ui: ui)
        if let update { model.updates.showDemo(update) }
        // It works like the real one: the Mac row opens, an event closes and comes back a moment later.
        model.toggleMac = { withAnimation(ui.spring) { ui.macOpen.toggle() } }
        let mode = ui.mode
        model.closeIsland = {
            withAnimation(ui.spring) { if ui.isExpanded { ui.panelEvent = false } else { ui.mode = .collapsed } }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                withAnimation(ui.spring) { if ui.isExpanded { ui.panelEvent = true } else { ui.mode = mode } }
            }
        }
        model.openIsland = { if let k = ui.island?.sessionKey, let s = store.session(k) { DeepLink.open(s) } }
        return Sample(id: name, model: model, base: mode)
    }
}

private struct GalleryContent: View {
    let sections: [Gallery.Section]
    /// For the picture: no animations (off screen nothing would animate and sizes would stay where they started).
    let still: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 32) {
            ForEach(sections) { section in
                VStack(alignment: .leading, spacing: 14) {
                    Text(section.id).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                    // Two columns, every cell built at once (a lazy grid guesses the heights of cells it has not built).
                    Grid(alignment: .top, horizontalSpacing: 16, verticalSpacing: 24) {
                        ForEach(Array(stride(from: 0, to: section.samples.count, by: 2)), id: \.self) { i in
                            GridRow {
                                GalleryCell(sample: section.samples[i], still: still)
                                if i + 1 < section.samples.count { GalleryCell(sample: section.samples[i + 1], still: still) } else { Color.clear }
                            }
                        }
                    }
                }
            }
        }
        .padding(24)
    }
}

private struct GalleryCell: View {
    let sample: Gallery.Sample
    let still: Bool

    /// In the window every cell keeps the room of a fully open panel: opening, clicking, the Mac row never
    /// move anything (the notch on top, the room below it where the panel drops, as on the screen).
    static let room: CGFloat = 720

    var body: some View {
        let ui = sample.model.ui
        VStack(spacing: 8) {
            Text(sample.id).font(.system(size: 12)).foregroundStyle(.white.opacity(0.9))
            NotchRootView(model: sample.model)
                // From the top: the root also holds the open panel's measuring twin, taller than a closed notch.
                .frame(width: ui.expandedOuterWidth, height: ui.shapeSize.height, alignment: .top)
                // In the window glass needs its own appearing animation (without it the glass buttons lose their glyphs).
                .transaction { if still { $0.animation = nil } }
                // As the real notch: the pointer opens it (an event goes on in the panel's notch), leaving closes it.
                .onHover { h in
                    guard !still, sample.base != .expanded else { return }
                    withAnimation(ui.spring) {
                        if h { ui.mode = .expanded; ui.panelEvent = sample.base == .island }
                        else { ui.panelEvent = false; ui.mode = sample.base }
                    }
                }
                .frame(height: still ? nil : Self.room, alignment: .top)
        }
        .frame(maxWidth: .infinity)
    }
}
