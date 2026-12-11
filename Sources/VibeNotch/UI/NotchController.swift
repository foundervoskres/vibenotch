import AppKit
import SwiftUI

@MainActor
@Observable
final class NotchUIState {
    enum Mode: Equatable { case collapsed, expanded, island }

    /// Where VibeNotch lives: the hardware notch, or a menu-bar item on screens without one.
    enum Placement: Equatable { case notch, menubar }

    var mode: Mode = .collapsed
    /// While the panel is open: an event shown in its notch, which grows into it as it does when closed.
    var panelEvent = false
    /// The words of the open panel or of an event: they come once the shape has almost grown, and go before it
    /// shrinks (an opacity on content already in place, never a transition with an animation of its own).
    var contentIn = true
    /// The glass look: the glass of the open panel or an event is on screen from its opening until it has shrunk
    /// back into the notch (a glass kept under the closed notch holds tens of MB).
    var glassOpen = false
    var placement: Placement = .notch
    var island: Island?
    /// The time the event on screen has left (its close button shows it).
    var islandClock: IslandClock?
    /// Hardware notch size in points.
    var notchWidth: CGFloat = 185
    var notchHeight: CGFloat = 32
    /// Panel pinned open by the user (remembered).
    /// The lock is remembered separately for the notch and for the menu bar.
    var notchPinned: Bool = UserDefaults.standard.bool(forKey: Pref.notchPinned) {
        didSet { UserDefaults.standard.set(notchPinned, forKey: Pref.notchPinned) }
    }
    var menuPinned: Bool = UserDefaults.standard.bool(forKey: Pref.menuPinned) {
        didSet { UserDefaults.standard.set(menuPinned, forKey: Pref.menuPinned) }
    }
    var pinned: Bool {
        get { placement == .menubar ? menuPinned : notchPinned }
        set { if placement == .menubar { menuPinned = newValue } else { notchPinned = newValue } }
    }
    /// The look of the open panel and events: Liquid Glass growing out of the notch (the default; macOS 26+),
    /// or the classic black notch. The collapsed notch is always black.
    enum Look: String, CaseIterable { case classic, glass }
    var look: Look = Look(rawValue: UserDefaults.standard.string(forKey: Pref.look) ?? "") ?? .glass {
        didSet { UserDefaults.standard.set(look.rawValue, forKey: Pref.look) }
    }
    /// The glass look in effect (it needs macOS 26).
    var glass: Bool {
        if #available(macOS 26.0, *) { return look != .classic }
        return false
    }

    /// Providers shown in the collapsed notch (0, 1 or 2). With none, the notch matches the hardware one.
    var providerCount = 0
    /// The Mac row shows its details (what uses the Mac, open ports). Closed again with the panel.
    /// One of the two rows open at a time: both open would not fit a laptop screen.
    var macOpen = false { didSet { if macOpen { scheduleOpen = false } } }
    /// The highlighted chat row: moved by ↑↓ and by the pointer alike.
    var selected: String?
    /// The scheduled-tasks row shows its tasks. Closed again with the panel.
    var scheduleOpen = false { didSet { if scheduleOpen { macOpen = false } } }
    /// The chats that left the list are shown under it. Closed again with the panel. Opening it closes the rows
    /// below, for room; opening one of those leaves it open: the panel does not shrink from under the click.
    var earlierOpen = false { didSet { if earlierOpen { macOpen = false; scheduleOpen = false } } }
    /// Scheduled tasks opened to show their latest runs.
    var openTasks: Set<String> = []
    /// Measured height of the expanded content; measured continuously, so it is known before opening.
    var expandedHeight: CGFloat = 360
    var reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

    let earRadius: CGFloat = 8
    let expandedWidth: CGFloat = 600
    let islandWingWidth: CGFloat = 150

    /// Both wings always have the same width, so the shape stays symmetric.
    let wingWidth: CGFloat = 92
    /// Where dots are, as x ranges inside the collapsed shape (set by the view).
    var dotZones: [ClosedRange<CGFloat>] = []
    var collapsedWidth: CGFloat { providerCount > 0 ? notchWidth + 2 * wingWidth + 2 * earRadius : notchWidth }
    /// The face's chin is as wide as the notch itself below its ears: narrower, it shows as a step under the cutout.
    var islandWidth: CGFloat {
        max(collapsedWidth, notchWidth + 2 * earRadius + (island?.isFace == true ? 0 : 2 * islandWingWidth))
    }
    /// The mascot's face under the closed notch (hello, goodbye): black on every look, one with the notch.
    var showsFace: Bool { mode == .island && island?.isFace == true }
    /// Measured height of the event under the notch (a permission request grows with its command).
    var islandContentHeight: CGFloat = 33
    var islandHeight: CGFloat { notchHeight + islandContentHeight }
    /// An event is drawn black, one with the notch: always in the classic look, and in the open panel's
    /// notch; only a closed-panel event on the glass look is a glass shape of its own.
    var islandIsBlack: Bool { !glass || mode == .expanded || island?.isFace == true }
    /// Space between the notch and an event's first line: a glass event gets air, as at its sides; a black
    /// one is one with the notch, so the text sits right under it (never in it: the content starts below
    /// `notchHeight`, where the top row and the cutout end).
    var islandTopInset: CGFloat { islandIsBlack ? 0 : 9 }
    var expandedOuterWidth: CGFloat { expandedWidth + 2 * earRadius }

    var shapeSize: CGSize {
        switch mode {
        case .collapsed: return CGSize(width: collapsedWidth, height: notchHeight)
        case .island: return CGSize(width: islandWidth, height: islandHeight)
        case .expanded: return CGSize(width: expandedOuterWidth, height: expandedHeight)
        }
    }

    var isExpanded: Bool { mode == .expanded }

    /// One spring for size and radii, with a little overshoot (Dynamic-Island feel).
    var spring: Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.3, dampingFraction: 0.8)
    }
    /// The mascot's chin (hello, goodbye): it drops like a drop and settles, a bouncier spring than the rest.
    var faceSpring: Animation {
        reduceMotion ? spring : .spring(response: 0.42, dampingFraction: 0.6)
    }
}

/// Owns one fixed-size transparent panel. The panel ignores the mouse everywhere except over
/// the current shape, so the menu bar and windows underneath stay usable. Hover intent is
/// tracked with mouse-moved monitors (event-driven, no timers).
@MainActor
final class NotchController: NSObject {
    let ui = NotchUIState()
    private var panel: NSPanel!
    /// The panel window (`make qa` sends it keys and captures it).
    var window: NSPanel { panel }
    private var collapseWork: DispatchWorkItem?
    /// Brings the words in once the shape has almost grown.
    private var revealWork: DispatchWorkItem?
    /// Takes the glass away once it has shrunk back into the notch.
    private var glassWork: DispatchWorkItem?
    /// Runs only while the panel is open unlocked (see `syncLeaveCheck`).
    private var leaveCheck: DispatchSourceTimer?
    /// Ends the event on screen when its clock runs out.
    private var islandWork: DispatchWorkItem?
    /// An event ended under the pointer: the notch does not open until the pointer has left it.
    private var holdUntilExit = false
    /// The open panel as it was when the pointer was last on it: a panel that got shorter under the pointer
    /// has not been left.
    private var rectUnderPointer: NSRect?
    /// Events waiting their turn, each with its clock: one carried between the closed notch and the open
    /// panel keeps the time it has left.
    private var islandQueue: [(island: Island, clock: IslandClock)] = []
    private var islandHovered: Bool { ui.islandClock?.hovered == true }
    private var monitors: [Any] = []
    private let panelSize = NSSize(width: 680, height: 760)

    var onExpand: (() -> Void)?
    /// A click on an event: open its chat (the app delegate knows the chats).
    var onOpenIsland: ((Island) -> Void)?
    /// An event comes on screen for the first time (its sound plays then, not when it joins the queue).
    var onShowIsland: ((Island) -> Void)?
    var onCollapse: (() -> Void)?
    /// Builds the SwiftUI content. It only exists while the notch is in use: in menu-bar mode the
    /// panel holds no views, so nothing in it observes or renders updates.
    private var makeContent: (() -> NSView)?
    private var hasContent = false

    func install<Content: View>(content: @escaping () -> Content) {
        let p = KeyPanel(contentRect: NSRect(origin: .zero, size: panelSize), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        // Over full-screen apps too: whether an agent waits matters there as much.
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        p.isMovable = false
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        // Locked open, a click gives it the keyboard; otherwise it never takes it.
        p.becomesKeyOnlyIfNeeded = false
        p.canKey = { [weak self] in self?.ui.pinned == true }
        p.animationBehavior = .none
        p.acceptsMouseMovedEvents = true
        p.ignoresMouseEvents = true
        let size = panelSize
        makeContent = {
            let host = FirstClickHostingView(rootView: content())
            host.sizingOptions = []
            host.frame = NSRect(origin: .zero, size: size)
            host.autoresizingMask = [.width, .height]
            return host
        }
        panel = p

        let handler: (NSEvent) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.mouseMoved() } }
        if let g = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged], handler: handler) { monitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged], handler: { e in handler(e); return e }) { monitors.append(l) }

        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(accessibilityChanged),
                                                          name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    @objc private func screensChanged() { layout() }
    @objc private func accessibilityChanged() { ui.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    static var notchScreen: NSScreen? { NSScreen.screens.first { $0.safeAreaInsets.top > 0 } }

    private var screen: NSScreen? { Self.notchScreen }
    /// Top edge of the shape: the top of the notch screen.
    private var topY: CGFloat = 0

    func setPlacement(_ p: NotchUIState.Placement) {
        if ui.placement != p {
            if ui.isExpanded { takeBackPanelEvent(); ui.mode = .collapsed; ui.glassOpen = false; onCollapse?() }
            ui.placement = p
        }
        if p == .menubar {
            islandQueue.removeAll()   // the menu bar has no events
            panel.orderOut(nil)
            if hasContent { panel.contentView = NSView(); hasContent = false }
        } else {
            if !hasContent, let v = makeContent?() { panel.contentView = v; hasContent = true }
            layout()
            panel.orderFrontRegardless()
            if ui.pinned { expand() }
        }
        syncLeaveCheck()
    }

    func layout() {
        guard ui.placement == .notch, let screen, let l = screen.auxiliaryTopLeftArea, let r = screen.auxiliaryTopRightArea else { return }
        let f = screen.frame
        ui.notchWidth = f.width - l.width - r.width
        ui.notchHeight = screen.safeAreaInsets.top
        topY = f.maxY
        panel.setFrame(NSRect(x: (f.midX - panelSize.width / 2).rounded(), y: topY - panelSize.height,
                              width: panelSize.width, height: panelSize.height), display: true)
    }

    // MARK: Hover intent

    /// The current silhouette in screen coordinates.
    private func shapeRect(margin: CGFloat = 0) -> NSRect {
        guard let screen else { return .zero }
        let s = ui.shapeSize
        let f = screen.frame
        return NSRect(x: f.midX - s.width / 2, y: topY - s.height, width: s.width, height: s.height)
            .insetBy(dx: -margin, dy: -margin)
    }

    private func mouseMoved() {
        if frozen { return }
        // Dragging a window or a file across the top of the screen does not open the panel.
        if NSEvent.pressedMouseButtons & 1 != 0, !ui.isExpanded { return }
        pointerMoved(to: pointer())
    }

    /// Where the pointer is now decides what the notch does (called with a given point in tests).
    func pointerMoved(to p: NSPoint) {
        // Cheap exit for the common case: pointer well below the notch and its event (one with a command and
        // Allow is taller than a fixed band: its buttons must still take the click).
        if ui.placement == .menubar { return }
        if !ui.isExpanded, p.y < topY - ui.shapeSize.height - 20 {
            if !panel.ignoresMouseEvents { panel.ignoresMouseEvents = true }
            // Left an event it was pointing at in one quick move: its time runs at full speed again.
            if ui.mode == .island { setIslandHovered(false) }
            return
        }
        let overShape = shapeRect().contains(p)
        if panel.ignoresMouseEvents != (!overShape || frozen) { panel.ignoresMouseEvents = !overShape || frozen }

        if ui.mode == .island {
            // The notch itself still opens the panel; the event goes on in the open panel's notch.
            if notchRect().contains(p), !inDotZone(p) {
                collapseWork?.cancel(); collapseWork = nil
                expand()
                return
            }
            // The event below it waits under the pointer (people point at it to read or click it): its
            // time stands still there, never starts over. Clicking it opens its chat.
            setIslandHovered(overShape)
            return
        }
        // An event in the open panel's notch waits under the pointer too.
        if ui.panelEvent { setIslandHovered(eventRect().contains(p)) }
        // The pointer stayed where an event just was: the panel does not open by itself.
        if holdUntilExit {
            if overShape { return }
            holdUntilExit = false
        }
        // Over the dots of the collapsed notch: no expanding — dots show a tooltip and open their chat on click.
        if ui.mode != .expanded, overShape, inDotZone(p) { return }

        // Hysteresis: once open, the panel stays open within a 10 pt margin around it.
        let inside = ui.isExpanded ? shapeRect(margin: 10).contains(p) : overShape
        if inside {
            rectUnderPointer = shapeRect(margin: 10)
            collapseWork?.cancel(); collapseWork = nil
            // Instant: open on the first mouse event over the shape.
            if !ui.isExpanded { expand() }
        } else {
            if ui.isExpanded, rectUnderPointer?.contains(p) == true { return }
            rectUnderPointer = nil
            if ui.isExpanded, !ui.pinned, collapseWork == nil {
                // Close almost at once; the 10 pt margin above already prevents flicker at the edge.
                let w = DispatchWorkItem { [weak self] in
                    self?.collapseWork = nil
                    self?.collapse()
                }
                collapseWork = w
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.04, execute: w)
            }
        }
    }

    /// The words come in a moment after the shape starts to grow: by then it has almost reached its size.
    private func reveal() {
        revealWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self, self.ui.mode != .collapsed else { return }
            withAnimation(self.ui.reduceMotion ? .easeInOut(duration: 0.15) : .easeOut(duration: 0.15)) { self.ui.contentIn = true }
        }
        revealWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + (ui.reduceMotion ? 0 : 0.08), execute: w)
    }

    /// The glass goes once it has shrunk back into the notch (the spring has settled by then).
    private func releaseGlass() {
        glassWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self, self.ui.mode == .collapsed else { return }
            self.ui.glassOpen = false
        }
        glassWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: w)
    }

    /// The words go first, quickly; the shape then shrinks back into the notch.
    private func hideContent() {
        revealWork?.cancel(); revealWork = nil
        withAnimation(.easeIn(duration: 0.07)) { ui.contentIn = false }
    }

    /// The event in the open panel's notch, in screen coordinates.
    private func eventRect() -> NSRect {
        guard let screen else { return .zero }
        let f = screen.frame
        return NSRect(x: f.midX - ui.islandWidth / 2, y: topY - ui.islandHeight, width: ui.islandWidth, height: ui.islandHeight)
    }

    /// The collapsed notch (the top row in every mode), in screen coordinates.
    private func notchRect() -> NSRect {
        guard let screen else { return .zero }
        return NSRect(x: screen.frame.midX - ui.collapsedWidth / 2, y: topY - ui.notchHeight,
                      width: ui.collapsedWidth, height: ui.notchHeight)
    }

    /// Over the dots of the top row (they are placed within the collapsed notch, whatever the mode).
    private func inDotZone(_ p: NSPoint) -> Bool {
        guard ui.providerCount > 0 else { return false }
        let notch = notchRect()
        guard notch.contains(p) else { return false }
        let x = p.x - notch.minX
        return ui.dotZones.contains { $0.lowerBound - 3 <= x && x <= $0.upperBound + 3 }
    }

    /// Setting, off by default: keep the notch out of every screen capture. macOS cannot tell a call's
    /// screen sharing from the user's own screenshot, so this hides it from both.
    func applyPrivacy(hide: Bool) {
        panel.sharingType = hide ? .none : .readOnly
    }

    /// `locking`: the lock goes with the opening, in the same transaction (two changes made one after
    /// the other can leave the new content drawn with the first only: unlocked, or not shown at all).
    func expand(locking: Bool = false) {
        guard !ui.isExpanded else { return }
        // An event on screen goes on in the open panel's notch, once the panel is open.
        if ui.mode == .island { carryIsland() }
        Stats.add("mode.expanded")
        rectUnderPointer = nil
        withAnimation(ui.spring) {
            if locking { ui.pinned = true }
            ui.contentIn = false
            ui.glassOpen = true
            ui.mode = .expanded
        }
        reveal()
        panel.ignoresMouseEvents = frozen
        syncLeaveCheck()
        onExpand?()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { self.showNextIsland() }
    }

    /// The panel closes: an event in its notch goes on under the closed notch.
    private func takeBackPanelEvent() {
        guard ui.panelEvent else { return }
        carryIsland()
        ui.panelEvent = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.showNextIsland() }
    }

    /// Where the pointer is (`make qa` moves its own).
    var pointer: () -> NSPoint = { NSEvent.mouseLocation }
    /// Keeps the panel open without remembering it (screenshots, development).
    var debugHold = false
    /// Screenshots, recordings, `make qa`: the real pointer takes no part and the panel never takes the mouse.
    var frozen = false

    /// Demo screenshots of other windows: the panel (and its own backdrop) out of the way.
    func hideForDemo() { panel.orderOut(nil) }

    // MARK: The lock
    //
    // One rule: a locked panel stays open until it is unlocked; an unlocked one is open exactly while the
    // pointer is on it (with a 10 pt margin). Unlocking is the same as having opened it by pointing: if the
    // pointer is not on it, it closes. The lock never animates on its own: a second animation next to the
    // panel's spring can leave its content on screen with the panel closed.

    /// `unlocking`: the lock goes with the close, in the same transaction.
    func collapse(unlocking: Bool = false) {
        guard ui.isExpanded, unlocking || !ui.pinned, !debugHold, NSApp.modalWindow == nil else { return }
        Stats.add("mode.collapsed")
        takeBackPanelEvent()
        hideContent()
        withAnimation(ui.spring) {
            if unlocking { ui.pinned = false }
            ui.mode = .collapsed
        }
        releaseGlass()
        panel.ignoresMouseEvents = frozen || !shapeRect().contains(pointer())
        syncLeaveCheck()
        onCollapse?()
    }

    /// Collapse even when locked open (e.g. while the Settings window is shown).
    func stepAside() {
        guard ui.isExpanded else { return }
        takeBackPanelEvent()
        hideContent()
        withAnimation(ui.spring) { ui.mode = .collapsed }
        releaseGlass()
        panel.ignoresMouseEvents = true
        syncLeaveCheck()
        onCollapse?()
    }

    /// Undo `stepAside` for a locked-open panel.
    func comeBack() {
        if ui.pinned { expand() }
    }

    /// The shortcut: open (if needed) and lock the panel; the caller gives it the keyboard.
    func openLocked() -> NSWindow? {
        guard ui.placement == .notch else { return nil }
        if ui.isExpanded { ui.pinned = true } else { expand(locking: true) }
        panel.ignoresMouseEvents = frozen
        syncLeaveCheck()
        return panel
    }

    /// The shortcut or Esc on the locked panel: unlock and close it, wherever the pointer is.
    func closeUnlocked() {
        // The pointer resting on the notch does not open it again at once.
        if ui.isExpanded, shapeRect().contains(pointer()) { holdUntilExit = true }
        collapse(unlocking: true)
        if ui.pinned { ui.pinned = false }   // already closed (or a modal window kept it open)
        syncLeaveCheck()
    }

    /// The lock button. Unlocked, the panel is one the pointer opened: it stays while the pointer is on it.
    func togglePinned() {
        guard ui.isExpanded else { return }   // the lock is part of the open panel
        ui.pinned.toggle()
        syncLeaveCheck()
        if !ui.pinned { pointerMoved(to: pointer()) }
    }

    /// An unlocked open panel closes on the pointer's next move off it. Moves can go unreported (another
    /// app's window takes them, a modal alert held the close back), so while — and only while — the panel
    /// is open unlocked, the pointer is also looked at a few times a second. Never while closed or locked.
    private func syncLeaveCheck() {
        let needed = ui.placement == .notch && ui.isExpanded && !ui.pinned
        if needed, leaveCheck == nil {
            let t = DispatchSource.makeTimerSource(queue: .main)
            t.schedule(deadline: .now() + 0.25, repeating: 0.25, leeway: .milliseconds(100))
            t.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.mouseMoved() } }
            t.resume()
            leaveCheck = t
        } else if !needed, let t = leaveCheck {
            t.cancel()
            leaveCheck = nil
        }
    }

    // MARK: Islands
    //
    // One event at a time, in the order they came, each shown once. Each lives `Island.duration` of its
    // own time: at full speed, standing still while pointed at, never started over. A click on it opens
    // its chat; its close button, or its time running out, takes it away; then the next one follows.

    /// Events, one after another: under the closed notch, or in the open panel's notch (the chat's row
    /// lights up as well). Only where VibeNotch lives in the notch.
    func present(_ island: Island) {
        guard ui.placement == .notch else { return }
        if islandQueue.count > 4 { islandQueue.removeFirst() }
        islandQueue.append((island, IslandClock(total: island.duration)))
        // On the next pass of the main queue: an event can arrive in the middle of another view update
        // (inside someone's animation), where a state change can be lost.
        DispatchQueue.main.async { self.showNextIsland() }
    }

    private func showNextIsland() {
        guard ui.placement == .notch, !islandQueue.isEmpty,
              ui.mode == .collapsed || (ui.isExpanded && !ui.panelEvent) else { return }
        var (i, clock) = islandQueue.removeFirst()
        let fresh = clock.fresh
        clock.start(at: Date())
        ui.island = i
        ui.islandClock = clock
        if ui.mode == .collapsed {
            Stats.add("mode.island")
            withAnimation(i.isFace ? ui.faceSpring : ui.spring) {
                ui.contentIn = i.isFace   // the mascot's face comes with its chin
                if !i.isFace { ui.glassOpen = true }
                ui.mode = .island
            }
            if !i.isFace { reveal() }
        } else {
            Stats.add("mode.panelEvent")
            withAnimation(ui.spring) { ui.panelEvent = true }
        }
        if fresh { onShowIsland?(i) }
        scheduleIslandEnd()
    }

    /// The event on screen moves between the closed notch and the open panel: it waits at the head of the
    /// queue with the time it has left (its clock stands still meanwhile). One almost over just goes.
    private func carryIsland() {
        islandWork?.cancel()
        guard let i = ui.island, var clock = ui.islandClock, clock.running else { return }
        clock.stop(at: Date())
        ui.islandClock = clock
        if clock.left(at: Date()) > 0.5 { islandQueue.insert((i, clock), at: 0) }
    }

    private func setIslandHovered(_ hovered: Bool) {
        guard var clock = ui.islandClock, clock.running, clock.hovered != hovered else { return }
        clock.setHovered(hovered, at: Date())
        ui.islandClock = clock
        scheduleIslandEnd()
    }

    private func scheduleIslandEnd() {
        islandWork?.cancel()
        guard let clock = ui.islandClock, clock.ticking else { return }   // pointed at: it waits
        let w = DispatchWorkItem { [weak self] in self?.endIsland() }
        islandWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + clock.untilEnd(at: Date()), execute: w)
    }

    /// The event on screen goes (its time ran out, or its close button); the next one follows.
    func endIsland() {
        guard ui.mode == .island || ui.panelEvent else { return }
        islandWork?.cancel()
        let hovered = islandHovered
        ui.islandClock?.stop(at: Date())
        if ui.panelEvent {
            withAnimation(ui.spring) { ui.panelEvent = false }
        } else {
            let p = pointer()
            if hovered || shapeRect().contains(p) { holdUntilExit = true }
            let face = ui.island?.isFace == true
            if !face { hideContent() }
            withAnimation(face ? ui.faceSpring : ui.spring) { ui.mode = .collapsed }
            releaseGlass()
            panel?.ignoresMouseEvents = frozen || !shapeRect().contains(p)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.showNextIsland() }
    }

    /// A click on the event: its chat opens in the agent's app, the event goes.
    func islandClicked() {
        guard ui.mode == .island || ui.panelEvent, let i = ui.island else { return }
        onOpenIsland?(i)
        endIsland()
    }

    /// The chat behind a permission event moved on (answered here or in the app): take its event away.
    func dismissIsland(sessionKey: String) {
        islandQueue.removeAll { $0.island.sessionKey == sessionKey }
        guard ui.mode == .island || ui.panelEvent, ui.island?.sessionKey == sessionKey else { return }
        endIsland()
    }
}

/// A borderless panel that can take the keyboard only while locked open. It never activates
/// VibeNotch: the app the user is in stays in front.
final class KeyPanel: NSPanel {
    var canKey: () -> Bool = { false }
    override var canBecomeKey: Bool { canKey() }
}

/// The notch panel is never key; without this the first click on a button would only focus the window.
final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
