import AppKit
import VibeNotchKit
import SwiftUI

// MARK: - Collapsed

/// Only provider marks and one dot per visible chat. The hardware notch separates providers:
/// the first active provider sits in the left wing (dots, then its mark at the notch edge),
/// the second in the right wing (mark at the notch edge, then dots). With one agent app running, its dots
/// take the right wing; with several they stay next to their mark, so it is clear whose they are.
struct CollapsedWings: View {
    let model: AppModel

    // Geometry (points) inside the collapsed shape.
    static let mark: CGFloat = 20, gap: CGFloat = 7, notchGap: CGFloat = 6

    static func dotsWidth(_ n: Int) -> CGFloat { CGFloat(n) * 8 + CGFloat(max(0, n - 1)) * 4 }

    /// How many dots a wing holds (each 8 wide, 4 apart, 3 clear of the ear): 5 next to a mark, 7 in a
    /// wing of dots only. More chats than that: the first ones, the most urgent (dots follow the rows).
    static func capacity(alone: Bool, wing: CGFloat) -> Int {
        let room = wing - notchGap - 3 - (alone ? 0 : mark + gap)
        return max(1, Int((room + 4) / 12))
    }

    /// The first provider: its mark in the left wing at the notch edge, its dots next to it, or (`split`) in the
    /// right wing at the notch edge. The second takes the right wing.
    struct Layout: Equatable {
        var markX: [CGFloat] = []
        var dotsX: [CGFloat] = []
        var dotsW: [CGFloat] = []
        var leftDots: [Bool] = []
        var count: [Int] = []
    }

    /// `apps`: how many agents' apps are running.
    static func layout(_ groups: [SessionStore.ProviderGroup], apps: Int, ui: NotchUIState) -> Layout {
        let split = groups.count == 1 && apps < 2
        let notchStart = ui.earRadius + ui.wingWidth
        let notchEnd = notchStart + ui.notchWidth
        var l = Layout()
        for (i, g) in groups.enumerated() {
            let n = min(g.dots.count, capacity(alone: split, wing: ui.wingWidth))
            let w = dotsWidth(n)
            l.count.append(n)
            if i == 0 {
                let mx = notchStart - notchGap - mark
                l.markX.append(mx)
                if split {
                    l.dotsX.append(notchEnd + notchGap); l.leftDots.append(false)
                } else {
                    l.dotsX.append(mx - gap - w); l.leftDots.append(true)
                }
            } else {
                let mx = notchEnd + notchGap
                l.markX.append(mx)
                l.dotsX.append(mx + mark + gap); l.leftDots.append(false)
            }
            l.dotsW.append(w)
        }
        return l
    }

    var body: some View {
        let ui = model.ui
        let groups = model.store.providerGroups
        let l = Self.layout(groups, apps: model.store.runningAgents.count, ui: ui)
        ZStack(alignment: .topLeading) {
            ForEach(Array(groups.enumerated()), id: \.element.agent) { i, g in
                ProviderMark(group: g, model: model)
                    .offset(x: l.markX[i], y: (ui.notchHeight - Self.mark) / 2)
                    .transition(.opacity)
                ProviderDots(group: g, limit: l.count[i], nearMarkFirst: l.leftDots[i], tooltipOnLeft: l.leftDots[i], model: model)
                    .frame(width: l.dotsW[i], height: ui.notchHeight)
                    .offset(x: l.dotsX[i])
                    .transition(.opacity)
            }
        }
        .frame(width: ui.collapsedWidth, height: ui.notchHeight, alignment: .topLeading)
        .animation(ui.spring, value: l)
        .animation(ui.spring, value: groups.map(\.agent))
        .onChange(of: l) { _, new in ui.dotZones = Self.zones(new) }
        .onChange(of: groups.count) { _, n in withAnimation(ui.spring) { ui.providerCount = n } }
        .onAppear {
            ui.providerCount = groups.count
            ui.dotZones = Self.zones(l)
        }
    }

    /// What clicks open a chat rather than the panel: the dots and the marks.
    static func zones(_ l: Layout) -> [ClosedRange<CGFloat>] {
        zip(l.dotsX, l.dotsW).map { $0...($0 + $1) } + l.markX.map { $0...($0 + mark) }
    }
}

/// A click opens the provider's most urgent chat, as its first dot does; under the pointer it grows a little;
/// while its app is in front it glows.
private struct ProviderMark: View {
    let group: SessionStore.ProviderGroup
    let model: AppModel
    private let hover = State(initialValue: false)
    /// Claude's clay; Codex's icon is white.
    private var isClaude: Bool { group.agent == AgentInfo.claude }
    private var tint: Color { isClaude ? Theme.clay : .white }
    var body: some View {
        let front = model.store.frontAgents.contains(group.agent)
        AgentBadge(agent: group.agent, size: 18)
            // Its app is in front: a soft glow.
            // Short and dense, so it stays inside the notch: a tight rim and a close halo. Clay on a clay
            // icon needs a little more to read as clearly as white around Codex's.
            .shadow(color: tint.opacity(front ? 1 : 0), radius: 1.5)
            .shadow(color: tint.opacity(front ? (isClaude ? 0.8 : 0.6) : 0), radius: 4)
            .scaleEffect(hover.wrappedValue ? 1.15 : 1)
            .frame(width: CollapsedWings.mark, height: CollapsedWings.mark)
            .contentShape(Rectangle())
            .onHover { on in withAnimation(model.ui.spring) { hover.wrappedValue = on } }
            .onTapGesture { if let d = group.dots.first, let s = model.store.session(d.key) { DeepLink.open(s) } }
    }
}

struct ProviderDots: View {
    let group: SessionStore.ProviderGroup
    /// The dots that fit; the others are in the panel.
    var limit = 5
    /// Dots left of the mark: the first chat sits next to the mark, so the order is reversed.
    let nearMarkFirst: Bool
    let tooltipOnLeft: Bool
    let model: AppModel
    var height: CGFloat? = nil
    private let hovered = State<String?>(initialValue: nil)

    var body: some View {
        let shown = Array(group.dots.prefix(limit))
        let list = nearMarkFirst ? shown.reversed() : shown
        let h = height ?? model.ui.notchHeight
        HStack(spacing: 4) {
            ForEach(list) { d in
                DotView(status: d.status, reduceMotion: model.ui.reduceMotion, popsIn: true)
                    .frame(width: 6, height: 6)
                    .scaleEffect(hovered.wrappedValue == d.key ? 1.5 : 1)
                    .animation(model.ui.spring, value: hovered.wrappedValue == d.key)
                    .allowsHitTesting(false)
                    .padding(.horizontal, 1)
                    .frame(height: h)
                    .contentShape(Rectangle())
                    .onHover { on in hovered.wrappedValue = on ? d.key : (hovered.wrappedValue == d.key ? nil : hovered.wrappedValue) }
                    .onTapGesture { open(d) }
            }
        }
        .overlay(alignment: tooltipOnLeft ? .topTrailing : .topLeading) { tooltip(h) }
    }

    @ViewBuilder private func tooltip(_ h: CGFloat) -> some View {
        if let key = hovered.wrappedValue, let d = group.dots.first(where: { $0.key == key }) {
            Text(d.title.isEmpty ? AgentInfo.shortName(group.agent) : d.title)
                .font(.system(size: 11.5, weight: .medium)).foregroundStyle(Theme.text)
                .lineLimit(1).truncationMode(.tail)
                .frame(maxWidth: 320)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(Capsule().fill(Color.black).overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 0.5)))
                .fixedSize()
                .offset(y: h + 6)
                .allowsHitTesting(false)
        }
    }

    private func open(_ d: SessionStore.Dot) {
        if let s = model.store.session(d.key) { DeepLink.open(s) }
    }
}

/// A status dot animated by Core Animation (runs in the render server, no per-frame app work):
/// working breathes, background breathes slowly as a ring, waiting pulses, others are still. A new status
/// hops and fades over (done rings once); in the notch's wings a new chat's dot pops in.
struct DotView: NSViewRepresentable {
    var status: SessionStatus
    var reduceMotion: Bool
    /// A segment of a bar instead of a dot (the plan's current step).
    var capsule = false
    /// Working and background on a light surface (the menu bar in light mode): not white.
    var neutral: Color = Theme.working
    /// On a light surface the status colours are darker, so they still stand out from it.
    var onLight = false
    /// A new dot pops in (the notch's wings: a new chat; not rows drawn again as the panel opens).
    var popsIn = false

    func makeNSView(context: Context) -> DotNSView {
        let v = DotNSView()
        v.capsule = capsule
        return v
    }
    func updateNSView(_ v: DotNSView, context: Context) {
        let motion: DotNSView.Motion = reduceMotion ? .none
            : status == .working ? .breathe : status == .background ? .slowBreathe : status == .waiting ? .pulse : .none
        let color = status == .working || status == .background ? neutral : onLight ? Theme.colorOnLight(status) : Theme.color(status)
        // "Differentiate without color": failed is a square, waiting a diamond, the rest stay round.
        let shape: DotNSView.Shape = capsule || !NSWorkspace.shared.accessibilityDisplayShouldDifferentiateWithoutColor ? .round
            : status == .error ? .square : status == .waiting ? .diamond : .round
        v.update(color: NSColor(color), hollow: status == .background, motion: motion, shape: shape,
                 status: status, reacts: !reduceMotion && !capsule, popsIn: popsIn)
    }
}

final class DotNSView: NSView {
    enum Motion { case none, breathe, slowBreathe, pulse }
    enum Shape { case round, square, diamond }
    /// Carries the one-off reactions (a new dot, a new status), so the shape's turn and the pulse stay free.
    private let bouncer = CALayer()
    /// Holds the shape's turn (a diamond), so the dot's own transform stays free for the pulse.
    private let holder = CALayer()
    private let dot = CALayer()
    private var motion: Motion?
    private var shape = Shape.round
    private var color: NSColor?
    private var status: SessionStatus?
    var capsule = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.addSublayer(bouncer)
        bouncer.addSublayer(holder)
        holder.addSublayer(dot)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let side = min(bounds.width, bounds.height)
        for l in [bouncer, holder] {
            l.bounds = bounds
            l.position = CGPoint(x: bounds.midX, y: bounds.midY)
        }
        holder.transform = shape == .diamond
            ? CATransform3DConcat(CATransform3DMakeScale(0.8, 0.8, 1), CATransform3DMakeRotation(.pi / 4, 0, 0, 1))
            : CATransform3DIdentity
        dot.bounds = capsule ? CGRect(origin: .zero, size: bounds.size) : CGRect(x: 0, y: 0, width: side, height: side)
        dot.position = CGPoint(x: bounds.midX, y: bounds.midY)
        dot.cornerRadius = shape == .round ? side / 2 : side * 0.18
        CATransaction.commit()
    }

    /// `reacts`: a new status gets a moment (a hop and the colour fading over; done also rings once),
    /// and with `popsIn` a new dot pops in. Nothing runs between changes.
    func update(color: NSColor, hollow: Bool, motion: Motion, shape: Shape = .round,
                status: SessionStatus? = nil, reacts: Bool = false, popsIn: Bool = false) {
        if shape != self.shape { self.shape = shape; needsLayout = true }
        let (oldColor, oldStatus) = (self.color, self.status)
        self.color = color
        self.status = status
        CATransaction.begin(); CATransaction.setDisableActions(true)
        dot.backgroundColor = hollow ? nil : color.cgColor
        dot.borderColor = color.cgColor
        dot.borderWidth = hollow ? 1.5 : 0
        CATransaction.commit()
        if reacts, let status {
            if oldStatus == nil { if popsIn { pop() } }
            else if oldStatus != status, let oldColor { changed(from: oldColor, hollow: hollow, done: status == .idle) }
        }
        guard motion != self.motion else { return }
        self.motion = motion
        dot.removeAnimation(forKey: "breathe")
        dot.removeAnimation(forKey: "pulse")
        switch motion {
        case .none:
            break
        case .breathe, .slowBreathe:
            let a = CABasicAnimation(keyPath: "opacity")
            // Deep enough to read as alive at a glance, never gone.
            a.fromValue = 1; a.toValue = motion == .breathe ? 0.3 : 0.4
            a.duration = motion == .breathe ? Self.beat : Self.beat * 2; a.autoreverses = true; a.repeatCount = .infinity
            a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            Self.inStep(a)
            dot.add(a, forKey: "breathe")
        case .pulse:
            let a = CABasicAnimation(keyPath: "transform.scale")
            a.fromValue = 1; a.toValue = 1.4
            a.duration = Self.beat / 2; a.autoreverses = true; a.repeatCount = .infinity
            a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            Self.inStep(a)
            dot.add(a, forKey: "pulse")
        }
    }

    /// A new chat's dot: from nothing, a little past its size, settled.
    private func pop() {
        let a = CAKeyframeAnimation(keyPath: "transform.scale")
        a.values = [0, 1.25, 1]; a.keyTimes = [0, 0.6, 1]; a.duration = 0.4
        a.timingFunctions = [CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .easeInEaseOut)]
        bouncer.add(a, forKey: "pop")
    }

    /// A new status: the dot hops while its colour fades over; a finished chat also sends out one ring.
    private func changed(from old: NSColor, hollow: Bool, done: Bool) {
        let hop = CAKeyframeAnimation(keyPath: "transform.scale")
        hop.values = [1, 1.55, 1]; hop.keyTimes = [0, 0.45, 1]; hop.duration = 0.32
        hop.timingFunctions = [CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .easeInEaseOut)]
        bouncer.add(hop, forKey: "hop")
        let fade = CABasicAnimation(keyPath: hollow ? "borderColor" : "backgroundColor")
        fade.fromValue = old.cgColor; fade.duration = 0.25
        dot.add(fade, forKey: "fade")
        guard done, !capsule, let color else { return }
        let ring = CALayer()
        ring.bounds = dot.bounds; ring.position = dot.position
        ring.cornerRadius = dot.bounds.width / 2
        ring.borderColor = color.cgColor; ring.borderWidth = 1.2
        ring.opacity = 0
        bouncer.addSublayer(ring)
        CATransaction.begin()
        CATransaction.setCompletionBlock { ring.removeFromSuperlayer() }
        let grow = CABasicAnimation(keyPath: "transform.scale"); grow.fromValue = 1; grow.toValue = 4
        let go = CABasicAnimation(keyPath: "opacity"); go.fromValue = 0.7; go.toValue = 0
        let both = CAAnimationGroup(); both.animations = [grow, go]; both.duration = 0.7
        both.timingFunction = CAMediaTimingFunction(name: .easeOut)
        ring.add(both, forKey: "ring")
        CATransaction.commit()
    }

    /// The one beat every status motion keeps (seconds): working breathes in 1 beat each way, background
    /// in 2, waiting pulses once a beat, a spinner turns once a beat. All on the same media clock, so
    /// different kinds rest at the same moment instead of drifting apart.
    static let beat: CFTimeInterval = 1.0

    /// Every dot of a kind in the same phase, wherever and whenever it appears: the cycle runs on the
    /// shared media clock rather than from the moment the dot was added.
    private static func inStep(_ a: CABasicAnimation) {
        a.timeOffset = CACurrentMediaTime().truncatingRemainder(dividingBy: a.duration * 2)
    }
}
