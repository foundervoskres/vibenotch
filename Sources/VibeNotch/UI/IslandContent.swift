import AppKit
import VibeNotchKit
import SwiftUI

// MARK: - Island

/// The event slides out as one line under the notch; the status in the wings stays visible. Pointed at
/// (its time stands still: it is being read), it opens up to show its text in full.
struct IslandContent: View {
    let model: AppModel

    var body: some View {
        let ui = model.ui
        VStack(spacing: 0) {
            Color.clear.frame(height: ui.notchHeight)
            if let i = ui.island, i.isFace {
                // Hello and goodbye: no words, the notch is the mascot and its chin has the eyes (drawn over the
                // whole event, so they can fly up into the wings).
                Color.clear
                    .frame(maxWidth: .infinity)
                    .frame(height: MascotFace.chin)
                    .background(GeometryReader { g in Color.clear.preference(key: IslandHeightKey.self, value: g.size.height) })
            } else if let i = ui.island {
                let session = i.sessionKey.flatMap { model.store.session($0) }
                let permission = i.kind == .permission ? session?.permission : nil
                let question = i.kind == .question ? session?.question : nil
                let reading = ui.islandClock?.hovered == true
                // Centred under the notch: what happened and in which chat, what it says, then the
                // command (full width, left-aligned inside) and the buttons.
                VStack(alignment: .center, spacing: 6) {
                    // One line: what happened in its status colour, then which chat (with two providers in the
                    // notch, the provider's mark first). The status never shrinks;
                    // a long name is cut short. An event about no chat (VibeNotch's own notice) is its title.
                    HStack(spacing: 7) {
                        // Two providers in the notch: whose chat it is.
                        if ui.providerCount > 1, let session {
                            AgentBadge(agent: session.agent, size: 15).padding(.trailing, -2)
                        }
                        if let eyes = i.mascot { IslandMascot(eyes: eyes) }
                        Text(i.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(i.subtitle == nil ? Theme.text : color(i.kind, glass: !ui.islandIsBlack))
                            .lineLimit(1).fixedSize().layoutPriority(1)
                        if let sub = i.subtitle, !sub.isEmpty {
                            Text(sub).font(.system(size: 13)).foregroundStyle(Theme.text)
                                .lineLimit(1).truncationMode(.tail)
                        }
                    }
                    .modifier(ShakesOnce(active: i.mascot == .crossed))
                    .padding(.horizontal, 24)   // clear of the close button, still centred
                    if let text = i.text, !text.isEmpty {
                        Text(text).font(.system(size: 12)).foregroundStyle(Theme.secondary)
                            .lineLimit(reading ? 4 : 1).truncationMode(.tail)
                            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    }
                    if let question {
                        Text(question.text).font(.system(size: 12.5)).foregroundStyle(Theme.text.opacity(0.85))
                            .lineLimit(reading ? 4 : 2).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    }
                    if let permission, let session {
                        // The same for every tool: what it asks to do, then what on.
                        if let n = permission.name {
                            Text(L.action(n)).font(.system(size: 12.5)).foregroundStyle(Theme.text.opacity(0.85)).lineLimit(1)
                        }
                        if let d = permission.detail { CommandBox(text: d, maxLines: 8) }
                        // Answered here only when the agent's hook waits for it; else a click opens the chat.
                        if permission.replyId != nil {
                            PermissionButtons(session: session, store: model.store, glass: ui.glass).padding(.top, 2)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                // At the end of the first line: closes the event without opening its chat.
                .overlay(alignment: .topTrailing) { IslandCloseButton(clock: ui.islandClock, action: model.closeIsland) }
                .padding(.top, ui.islandTopInset)
                .padding(.horizontal, 14 + ui.earRadius)
                .padding(.bottom, 11)
                // A click anywhere but its buttons opens the chat (like a click on its row).
                .contentShape(Rectangle())
                .onTapGesture { model.openIsland() }
                .background(GeometryReader { g in Color.clear.preference(key: IslandHeightKey.self, value: g.size.height) })
            }
        }
        .overlay(alignment: .top) {
            if let i = ui.island, i.isFace, let eyes = i.mascot { MascotFace(eyes: eyes, ui: ui).id(i.id) }
        }
        .onPreferenceChange(IslandHeightKey.self) { h in
            if h > 0, abs(h - ui.islandContentHeight) > 0.5 { withAnimation(ui.spring) { ui.islandContentHeight = h } }
        }
    }

    func color(_ k: Island.Kind, glass: Bool) -> Color {
        switch k {
        case .permission, .question: return Theme.amber
        case .done: return Theme.teal
        case .info: return Theme.text   // news, nothing to do: no status colour
        case .error: return glass ? Theme.redOnGlass : Theme.red
        }
    }
}

/// A small gray close button; its ring is the time the event has left and empties as it runs out
/// (and stops while pointed at). No color: color means status.
struct IslandCloseButton: View {
    let clock: IslandClock?
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().strokeBorder(Color.white.opacity(0.12), lineWidth: 1.5)
                CountdownRing(clock: clock)
                Image(systemName: "xmark").font(.system(size: 7, weight: .bold)).foregroundStyle(Theme.secondary)
            }
            .frame(width: 16, height: 16)
            // A target bigger than the ring (a near miss would open the chat instead), same layout.
            .padding(4).contentShape(Rectangle()).padding(-4)
        }
        .buttonStyle(.plain)
    }
}

/// The ring empties with one linear Core Animation (it runs in the render server: no work here per
/// frame, nothing re-rasterised), started again only when the clock changes speed.
private struct CountdownRing: NSViewRepresentable {
    let clock: IslandClock?
    func makeNSView(context: Context) -> CountdownRingView { CountdownRingView() }
    func updateNSView(_ v: CountdownRingView, context: Context) { v.show(clock) }
}

final class CountdownRingView: NSView {
    private let ring = CAShapeLayer()
    private var shown: IslandClock?

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        ring.fillColor = nil
        ring.strokeColor = NSColor(white: 1, alpha: 0.5).cgColor
        ring.lineWidth = 1.5
        ring.lineCap = .round
        layer?.addSublayer(ring)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        ring.frame = bounds
        // From the top, clockwise (the view is flipped).
        let path = CGMutablePath()
        path.addArc(center: CGPoint(x: bounds.midX, y: bounds.midY), radius: max(0, min(bounds.width, bounds.height) / 2 - 0.75),
                    startAngle: -.pi / 2, endAngle: 1.5 * .pi, clockwise: false)
        ring.path = path
        CATransaction.commit()
    }

    func show(_ clock: IslandClock?) {
        guard let clock, clock != shown else { return }
        shown = clock
        let now = Date()
        let from = clock.fraction(at: now)
        ring.removeAnimation(forKey: "drain")
        CATransaction.begin(); CATransaction.setDisableActions(true)
        ring.strokeEnd = clock.ticking ? 0 : from
        CATransaction.commit()
        guard clock.ticking else { return }
        let a = CABasicAnimation(keyPath: "strokeEnd")
        a.fromValue = from
        a.toValue = 0
        a.duration = clock.untilEnd(at: now)
        a.timingFunction = CAMediaTimingFunction(name: .linear)
        ring.add(a, forKey: "drain")
    }
}

/// The command / path a permission request is about: monospaced, wrapped, in full (up to `maxLines`).
struct CommandBox: View {
    let text: String
    var maxLines = 6
    /// Lines never break inside a flag (`--access` stays whole): an invisible word joiner after each hyphen.
    /// Only for drawing, so the text is not selectable (a copy would carry the joiners into a shell).
    static func unbroken(_ s: String) -> String { s.replacingOccurrences(of: "-", with: "-\u{2060}") }
    var body: some View {
        Text(verbatim: Self.unbroken(text))
            .font(.system(size: 11.5, design: .monospaced))
            .foregroundStyle(Theme.text)
            .lineLimit(maxLines)
            .truncationMode(.middle)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 9).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.tileFill))
    }
}

/// "Deny" and "Allow". Only an explicit click answers; nothing is ever decided automatically.
struct PermissionButtons: View {
    let session: AgentSession
    let store: SessionStore
    var glass = false
    var body: some View {
        HStack(spacing: 6) {
            PillButton(title: L.t("deny"), glass: glass) { store.answer(session, allow: false) }
            PillButton(title: L.t("allow"), primary: true, glass: glass) { store.answer(session, allow: true) }
        }
    }
}

/// A small HUD button: white for the main action, gray for the other. No color: color means status.
struct PillButton: View {
    var title: String
    var primary = false
    var glass = false
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 12, weight: .medium))
                .foregroundStyle(primary ? Color.black : Theme.text)
                .padding(.horizontal, 11).padding(.vertical, 4)
                .hudFill(Capsule(), primary: primary, glass: glass)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
