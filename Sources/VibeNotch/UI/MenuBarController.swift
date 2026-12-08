import AppKit
import SwiftUI

/// Menu-bar mode (no notch: lid closed with an external display, Macs without a notch, or by choice):
/// a status item with provider icons and dots; a click drops the same panel down under it, like a menu.
@MainActor
final class MenuBarController: NSObject {
    private var item: NSStatusItem?
    private var host: PassthroughHostingView<MenuBarLabel>?
    private var dropdown: NSPanel?
    private var monitors: [Any] = []
    private var repositionTries = 0
    private var shrinkWork: DispatchWorkItem?
    /// The content's height, as SwiftUI lays it out (0 until it has).
    private var contentHeight: CGFloat = 0
    private let model: AppModel
    var onOpen: (() -> Void)?
    var onClose: (() -> Void)?

    init(model: AppModel) { self.model = model }

    private var hideFromCapture = false

    /// Same rule as the notch: kept out of screenshots and screen recording when the setting is on.
    func applyPrivacy(hide: Bool) {
        hideFromCapture = hide
        dropdown?.sharingType = hide ? .none : .readOnly
    }

    func activate() {
        guard item == nil else { return }
        let it = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item = it   // before the label: its first width report must find the item
        let label = PassthroughHostingView(rootView: MenuBarLabel(model: model))
        label.translatesAutoresizingMaskIntoConstraints = true
        if let button = it.button {
            button.title = ""
            button.setAccessibilityLabel("VibeNotch")
            button.toolTip = "VibeNotch"
            button.target = self
            button.action = #selector(toggle)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            label.frame = NSRect(x: 0, y: 0, width: 60, height: button.bounds.height)
            host = label
            button.addSubview(label)
        }
        trackWidth()
        if model.ui.menuPinned { openWhenReady() }
    }

    /// The item's width follows its content: recomputed whenever the providers or their dots change.
    private func trackWidth() {
        guard item != nil else { return }
        let width = withObservationTracking {
            MenuBarLabel.width(for: model.store.providerGroups)
        } onChange: { [weak self] in
            DispatchQueue.main.async { self?.trackWidth() }
        }
        item?.length = width
        if let b = item?.button { host?.frame = NSRect(x: 0, y: 0, width: width, height: b.bounds.height) }
    }

    /// Leaving menu-bar mode drops every view of it: nothing here observes or renders updates any more.
    func deactivate() {
        close()
        dropdown = nil
        if let item { NSStatusBar.system.removeStatusItem(item) }
        item = nil
        host = nil
    }

    // MARK: Dropdown

    /// A click on the menu-bar item always opens or closes the panel (locked or not).
    @objc private func toggle() {
        if dropdown?.isVisible == true { close() } else { open() }
    }

    /// The status item gets its window a moment after it is created.
    private func openWhenReady(attempt: Int = 0) {
        guard item != nil, dropdown?.isVisible != true else { return }
        if item?.button?.window != nil { open(); return }
        guard attempt < 20 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self.openWhenReady(attempt: attempt + 1) }
    }

    func open() {
        guard item?.button?.window != nil else { return }
        let panel = dropdown ?? makeDropdown()
        dropdown = panel
        model.ui.mode = .expanded
        onOpen?()
        reposition()
        panel.alphaValue = 0
        panel.orderFrontRegardless()   // never makes VibeNotch active: the panel cannot take focus
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = model.ui.reduceMotion ? 0 : 0.14
            panel.animator().alphaValue = 1
        }
        updateDismissal()
    }

    /// Unlocked: behaves like a menu (a click elsewhere or Esc closes it). Locked: stays until the lock
    /// or the menu-bar item is clicked.
    private func updateDismissal() {
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors = []
        guard dropdown?.isVisible == true, !model.ui.menuPinned else { return }
        if let g = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }) { monitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: [.keyDown], handler: { [weak self] e in
            if e.keyCode == 53 { MainActor.assumeIsolated { self?.close() }; return nil }
            return e
        }) { monitors.append(l) }
    }

    func togglePinned() {
        model.ui.menuPinned.toggle()
        if model.ui.menuPinned { updateDismissal() } else { close() }
    }

    /// Under the item, clamped to its screen; called on open, when the content's height changes
    /// and when screens change (the panel follows the item).
    func reposition() {
        guard let panel = dropdown, let button = item?.button, let buttonWindow = button.window else { return }
        let size = CGSize(width: model.ui.expandedOuterWidth, height: contentHeight)
        guard size.height > 0 else { return }
        let anchor = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let screen = buttonWindow.screen ?? NSScreen.main
        // Right after creation the item's window is not in the menu bar yet: wait until it is.
        if let sf = screen?.frame, anchor.maxY < sf.maxY - 40 {
            repositionTries += 1
            if repositionTries < 30 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self.reposition() } }
            return
        }
        repositionTries = 0
        var x = anchor.midX - size.width / 2
        if let vf = screen?.visibleFrame { x = min(max(x, vf.minX + 8), vf.maxX - size.width - 8) }
        // Just under the menu bar: never covers it.
        let top = min(anchor.minY, screen?.visibleFrame.maxY ?? anchor.minY) - 6
        let frame = NSRect(x: x, y: top - size.height, width: size.width, height: size.height)
        // The content's view keeps one size, as tall as the screen, at the panel's top: the panel only shows
        // its top part. Resized with the panel, SwiftUI would first draw the old content at its new bottom.
        if let host = panel.contentView?.subviews.first {
            let tall = max(size.height, screen?.visibleFrame.height ?? size.height)
            if host.frame.size != CGSize(width: size.width, height: tall) { host.frame = NSRect(x: 0, y: 0, width: size.width, height: tall) }
        }
        // The content keeps to the top and its height follows the spring: the panel grows at once and
        // shrinks once the rows have closed, so it never cuts them off.
        shrinkWork?.cancel()
        if panel.isVisible, frame.height < panel.frame.height - 0.5 {
            let w = DispatchWorkItem { [weak panel] in panel?.setFrame(frame, display: true) }
            shrinkWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + (model.ui.reduceMotion ? 0.2 : 0.45), execute: w)
        } else {
            panel.setFrame(frame, display: true)
        }
    }

    /// The shortcut: the same dropdown as a click, locked; the caller gives it the keyboard.
    func openLocked() -> NSWindow? {
        guard item != nil else { return nil }
        if dropdown?.isVisible != true { open() }
        model.ui.menuPinned = true
        updateDismissal()
        return dropdown
    }

    /// The shortcut or Esc on the locked dropdown: unlock and close it.
    func closeUnlocked() {
        model.ui.menuPinned = false
        close()
    }

    func close() {
        shrinkWork?.cancel()
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors = []
        guard let panel = dropdown, panel.isVisible else { return }
        panel.orderOut(nil)
        contentHeight = 0
        dropdown = nil   // nothing hidden keeps observing and rendering; it is built again on open
        model.ui.mode = .collapsed
        onClose?()
    }

    private func makeDropdown() -> NSPanel {
        let p = KeyPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.canKey = { [weak self] in self?.model.ui.menuPinned == true }
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .popUpMenu
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.animationBehavior = .none
        p.sharingType = hideFromCapture ? .none : .readOnly
        let v = FirstClickHostingView(rootView: MenuDropdown(model: model) { [weak self] h in
            DispatchQueue.main.async { self?.contentHeight = h; self?.reposition() }
        })
        v.sizingOptions = []   // the panel is sized by `reposition`, under the item
        let box = FlippedView()
        box.addSubview(v)
        p.contentView = box
        return p
    }
}

/// Its subviews are laid out from the top.
final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// Lets clicks reach the status item button underneath.
final class PassthroughHostingView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The status item: provider icon and its dots; two providers side by side. Looks native at 24 pt,
/// in light and dark menu bars (the fallback glyph follows the menu bar's text colour).
struct MenuBarLabel: View {
    let model: AppModel

    static let icon: CGFloat = 15, iconGap: CGFloat = 5, dot: CGFloat = 6, dotGap: CGFloat = 3, groupGap: CGFloat = 10, pad: CGFloat = 6

    /// At most five dots, the most urgent first (as in the notch); the others are in the dropdown.
    static let maxDots = 5
    static func dotsWidth(_ n: Int) -> CGFloat { let n = min(n, maxDots); return CGFloat(n) * dot + CGFloat(max(0, n - 1)) * dotGap }

    static func width(for groups: [SessionStore.ProviderGroup]) -> CGFloat {
        if groups.isEmpty { return 26 }
        let content = groups.map { icon + iconGap + dotsWidth($0.dots.count) }.reduce(0, +) + CGFloat(groups.count - 1) * groupGap
        return (content + 2 * pad).rounded(.up)
    }

    var body: some View {
        let groups = model.store.providerGroups
        Group {
            if groups.isEmpty {
                // No agents: the mascot, in the bar's own colour, its eyes cut out.
                Mascot(eyes: .open, width: 18, fill: .primary, punched: true)
            } else {
                MenuBarGroups(groups: groups, reduceMotion: model.ui.reduceMotion)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Provider icons and their dots as in the status item; also the middle of the dropdown's top row.
struct MenuBarGroups: View {
    let groups: [SessionStore.ProviderGroup]
    var reduceMotion = false
    private typealias M = MenuBarLabel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: M.groupGap) {
            ForEach(groups) { g in
                HStack(spacing: M.iconGap) {
                    AgentBadge(agent: g.agent, size: M.icon)
                    HStack(spacing: M.dotGap) {
                        // Live, as in the notch: waiting pulses, working breathes (dark on a light menu bar).
                        ForEach(g.dots.prefix(M.maxDots)) { d in
                            DotView(status: d.status, reduceMotion: reduceMotion,
                                    neutral: scheme == .dark ? Theme.working : Color.black.opacity(0.75), onLight: scheme != .dark)
                                .frame(width: M.dot, height: M.dot)
                        }
                    }
                }
            }
        }
    }
}

/// The expanded panel, dropped under the status item.
struct MenuDropdown: View {
    let model: AppModel
    /// The content's height changed (rows came or went): the panel resizes to fit.
    var onResize: (CGFloat) -> Void = { _ in }
    var body: some View {
        ExpandedContent(model: model, live: true)
            .padding(.top, 10)
            .frame(width: model.ui.expandedOuterWidth)
            .fixedSize(horizontal: false, vertical: true)
            .background {
                let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
                if model.ui.glass { GlassLayer(shape: shape) } else { shape.fill(Color.black) }
            }
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .background(GeometryReader { g in
                Color.clear.onAppear { onResize(g.size.height) }.onChange(of: g.size.height) { _, h in onResize(h) }
            })
            .environment(\.colorScheme, .dark)
            .frame(maxHeight: .infinity, alignment: .top)   // in a taller panel (it shrinks later), at its top
    }
}
