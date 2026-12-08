import AppKit
import SwiftUI

/// The mascot from the icon. It has no name: it is VibeNotch itself, shown only where there is nothing to say about the agents
/// (no chats, hello and goodbye, just connected, could not connect, the settings, the empty menu bar). Black and
/// white only: in the app colour means status (a holiday hat is the one exception, and never near a chat).
/// The shape is the icon's body (Resources/AppIcon.icon/Assets/notch.svg). Its lids and gaze are a shape SwiftUI
/// animates, so it moves with springs only when something changes and draws nothing in between.
struct Mascot: View {
    enum Eyes: Equatable { case asleep, open, crossed, happy, squint }
    var eyes: Eyes = .open
    var width: CGFloat = 34
    var fill: Color = .black
    var eye: Color = .white.opacity(0.85)
    /// Eyes cut out of the body (the menu bar, where the body takes the bar's own colour).
    var punched = false
    /// Where open eyes look, -1…1 each way.
    var look: CGSize = .zero
    /// A hat on holidays (the empty list, the settings).
    var dressed = false

    var body: some View {
        let s = width / 766   // the body with its ears: 766 × 534 in the icon's units
        let shape = EyesShape(left: CGPoint(x: (413 - 129) * s, y: 330 * s), right: CGPoint(x: (611 - 129) * s, y: 330 * s),
                              radius: max(1.6, 56 * s), line: max(1.5, 30 * s), reach: CGSize(width: 46 * s, height: 26 * s),
                              style: eyes.style, lid: eyes == .asleep ? 0 : 1, look: look)
        ZStack {
            MascotBody().fill(fill)
            if punched { shape.fill(Color.black).blendMode(.destinationOut) } else { shape.fill(eye) }
        }
        .compositingGroup()
        .frame(width: width, height: width * 534 / 766)
        .overlay(alignment: .top) { if dressed, let h = Holiday.now { HolidayHat(holiday: h, width: width) } }
        // The hat takes its room in the layout: the mascot and its hat are centred as one.
        .padding(.top, dressed && Holiday.now != nil ? HolidayHat.rise(width) : 0)
        .accessibilityHidden(true)
    }
}

extension Mascot.Eyes {
    var style: EyesShape.Style {
        switch self {
        case .crossed: return .crossed
        case .happy: return .happy
        case .squint: return .squint
        case .asleep, .open: return .round
        }
    }
}

/// The body: the notch hanging from its top edge, the ears flaring into it.
struct MascotBody: Shape {
    func path(in r: CGRect) -> Path {
        let s = r.width / 766
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + (x - 129) * s, y: r.minY + y * s) }
        var b = Path()
        b.move(to: p(129, 0))
        b.addLine(to: p(895, 0))
        b.addQuadCurve(to: p(823, 72), control: p(823, 0))
        b.addLine(to: p(823, 298))
        b.addQuadCurve(to: p(587, 534), control: p(823, 534))
        b.addLine(to: p(437, 534))
        b.addQuadCurve(to: p(201, 298), control: p(201, 534))
        b.addLine(to: p(201, 72))
        b.addQuadCurve(to: p(129, 0), control: p(201, 0))
        b.closeSubpath()
        return b
    }
}

/// Two eyes. Round ones close with the lid (`lid` 0 is a sleepy arc, 1 open; a bouncy spring overshoots it and
/// the eyes pop), look `reach` points each way, and with `flight` 1 travel up to `targets` and shrink to
/// `targetRadius` (the status dots they become).
struct EyesShape: Shape {
    enum Style { case round, happy, crossed, squint }
    var left: CGPoint
    var right: CGPoint
    var radius: CGFloat
    var line: CGFloat
    var reach: CGSize
    var style: Style = .round
    var lid: CGFloat
    var look: CGSize = .zero
    var targets: [CGPoint] = []
    var targetRadius: CGFloat = 0
    var flight: CGFloat = 0

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>> {
        get { .init(.init(lid, flight), .init(look.width, look.height)) }
        set {
            lid = newValue.first.first; flight = newValue.first.second
            look = CGSize(width: newValue.second.first, height: newValue.second.second)
        }
    }

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let f = min(max(flight, 0), 1)
        for (i, c) in [left, right].enumerated() {
            var x = rect.minX + c.x + look.width * reach.width
            var y = rect.minY + c.y + look.height * reach.height
            var r = radius, l = lid
            if i < targets.count, f > 0 {
                let t = targets[i]
                x += (rect.minX + t.x - x) * f
                y += (rect.minY + t.y - y) * f - sin(f * .pi) * radius * 2   // up in an arc, not a straight slide
                r += (targetRadius - r) * f
                l += (1 - l) * f
            }
            p.addPath(eye(CGPoint(x: x, y: y), r, l, side: i == 0 ? -1 : 1))
        }
        return p
    }

    private func eye(_ c: CGPoint, _ r: CGFloat, _ lid: CGFloat, side: CGFloat) -> Path {
        let stroke = StrokeStyle(lineWidth: line, lineCap: .round)
        var e = Path()
        switch style {
        case .crossed:
            let d = r * 0.78
            e.move(to: CGPoint(x: c.x - d, y: c.y - d)); e.addLine(to: CGPoint(x: c.x + d, y: c.y + d))
            e.move(to: CGPoint(x: c.x + d, y: c.y - d)); e.addLine(to: CGPoint(x: c.x - d, y: c.y + d))
            return e.strokedPath(stroke)
        case .squint:
            // > <: screwed shut, each pointing at the other.
            let d = r * 0.8
            e.move(to: CGPoint(x: c.x + side * d, y: c.y - d * 0.8))
            e.addLine(to: CGPoint(x: c.x - side * d, y: c.y))
            e.addLine(to: CGPoint(x: c.x + side * d, y: c.y + d * 0.8))
            return e.strokedPath(StrokeStyle(lineWidth: line, lineCap: .round, lineJoin: .round))
        case .happy:
            e.move(to: CGPoint(x: c.x - r, y: c.y + r * 0.35))
            e.addQuadCurve(to: CGPoint(x: c.x + r, y: c.y + r * 0.35), control: CGPoint(x: c.x, y: c.y - r * 1.05))
            return e.strokedPath(stroke)
        case .round:
            if lid < 0.16 {
                e.move(to: CGPoint(x: c.x - r, y: c.y - r * 0.1))
                e.addQuadCurve(to: CGPoint(x: c.x + r, y: c.y - r * 0.1), control: CGPoint(x: c.x, y: c.y + r * 0.95))
                return e.strokedPath(stroke)
            }
            // Half-shut lids squash the eye from above; a popping eye is a little taller and narrower.
            let ry = r * min(max(lid, 0), 1.18), rx = r * min(max(2 - lid, 0.9), 1.12)
            return Path(ellipseIn: CGRect(x: c.x - rx, y: c.y + (r - ry) * 0.35 - ry, width: 2 * rx, height: 2 * ry))
        }
    }
}

/// Runs `change` after `delay` seconds inside `animation`: the mascot's moves, one after another.
@MainActor func mascotStep(_ delay: Double, _ animation: Animation?, _ change: @escaping () -> Void) {
    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { withAnimation(animation) { change() } }
}

var mascotStill: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

/// The days the mascot dresses up: New Year (December to 7 January) and Halloween (the last week of October).
enum Holiday {
    case newYear, halloween
    static var now: Holiday? { at(Date()) }
    static func at(_ d: Date) -> Holiday? {
        let c = Calendar.current.dateComponents([.month, .day], from: d)
        guard let m = c.month, let day = c.day else { return nil }
        if m == 12 || (m == 1 && day <= 7) { return .newYear }
        if m == 10 && day >= 25 { return .halloween }
        return nil
    }
}

/// A Santa hat or a pumpkin on the mascot's head, drawn above its top edge.
private struct HolidayHat: View {
    let holiday: Holiday
    let width: CGFloat

    /// How far the hat stands above the mascot's top edge.
    static func rise(_ width: CGFloat) -> CGFloat { width * 0.62 * 0.62 * 0.78 }

    var body: some View {
        let w = width * 0.62, h = w * 0.62
        Canvas { ctx, size in
            let W = size.width, H = size.height
            switch holiday {
            case .newYear:
                var cone = Path()
                cone.move(to: CGPoint(x: W * 0.06, y: H * 0.86))
                cone.addQuadCurve(to: CGPoint(x: W * 0.80, y: H * 0.14), control: CGPoint(x: W * 0.30, y: H * 0.02))
                cone.addQuadCurve(to: CGPoint(x: W * 0.92, y: H * 0.86), control: CGPoint(x: W * 0.78, y: H * 0.50))
                cone.closeSubpath()
                ctx.fill(cone, with: .color(Color(red: 0.85, green: 0.24, blue: 0.22)))
                ctx.fill(Path(roundedRect: CGRect(x: 0, y: H * 0.72, width: W, height: H * 0.28), cornerRadius: H * 0.14), with: .color(.white))
                ctx.fill(Path(ellipseIn: CGRect(x: W * 0.72, y: H * 0.02, width: H * 0.30, height: H * 0.30)), with: .color(.white))
            case .halloween:
                let body = CGRect(x: W * 0.16, y: H * 0.28, width: W * 0.68, height: H * 0.72)
                ctx.fill(Path(ellipseIn: body), with: .color(Color(red: 0.93, green: 0.52, blue: 0.13)))
                for f in [0.38, 0.62] as [CGFloat] {
                    var rib = Path()
                    rib.move(to: CGPoint(x: W * f, y: H * 0.32)); rib.addQuadCurve(to: CGPoint(x: W * f, y: H * 0.96), control: CGPoint(x: W * (f < 0.5 ? f - 0.08 : f + 0.08), y: H * 0.64))
                    ctx.stroke(rib, with: .color(.black.opacity(0.25)), lineWidth: max(0.8, W * 0.03))
                }
                ctx.fill(Path(roundedRect: CGRect(x: W * 0.46, y: H * 0.06, width: W * 0.09, height: H * 0.28), cornerRadius: W * 0.03),
                         with: .color(Color(red: 0.24, green: 0.43, blue: 0.07)))
            }
        }
        .frame(width: w, height: h)
        .offset(y: -h * 0.78)
        .allowsHitTesting(false)
    }
}

/// The empty list: the mascot asleep, breathing a few slow breaths and then still. With the pointer over it, it
/// wakes with a pop, follows the pointer a little behind it and blinks now and then; it dozes off when the
/// pointer leaves.
struct EmptyChats: View {
    // Plain State storage: the @State macro needs Xcode's SwiftUI macro plugin, which Command Line Tools lack.
    private let look = State(initialValue: CGSize.zero)
    private let awake = State(initialValue: false)
    private let blinking = State(initialValue: false)
    private let breath = State(initialValue: false)
    private let blinker = State<Task<Void, Never>?>(initialValue: nil)
    static let mascotWidth: CGFloat = 34

    var body: some View {
        HStack(spacing: 12) {
            Mascot(eyes: awake.wrappedValue && !blinking.wrappedValue ? .open : .asleep, width: Self.mascotWidth,
                   look: look.wrappedValue, dressed: true)
                .scaleEffect(x: 1, y: breath.wrappedValue ? 1.035 : 1, anchor: .top)
            VStack(alignment: .leading, spacing: 3) {
                Text(L.t("no.sessions")).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.secondary)
                Text(L.t("no.sessions.hint")).font(.system(size: 11.5)).foregroundStyle(Theme.tertiary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onAppear {
            // A few breaths, then nothing runs while the list just sits open.
            guard !mascotStill else { return }
            withAnimation(.easeInOut(duration: 1.8).repeatCount(5, autoreverses: true)) { breath.wrappedValue = true }
        }
        .onDisappear { blinker.wrappedValue?.cancel(); blinker.wrappedValue = nil }
        .onContinuousHover { phase in
            switch phase {
            case .active(let p):
                // From the mascot's eyes to the pointer, softened: a few points' move does not jerk them.
                let c = CGPoint(x: Self.mascotWidth / 2, y: 0)
                let target = CGSize(width: max(-1, min(1, (p.x - c.x) / 160)), height: max(-1, min(1, (p.y - 20) / 30)))
                if !awake.wrappedValue {
                    withAnimation(mascotStill ? .easeInOut(duration: 0.2) : .spring(response: 0.28, dampingFraction: 0.45)) {
                        awake.wrappedValue = true; breath.wrappedValue = false
                    }
                    startBlinking()
                }
                withAnimation(mascotStill ? nil : .spring(response: 0.25, dampingFraction: 0.8)) { look.wrappedValue = target }
            case .ended:
                blinker.wrappedValue?.cancel(); blinker.wrappedValue = nil
                withAnimation(.spring(response: 0.7, dampingFraction: 1)) {
                    awake.wrappedValue = false; blinking.wrappedValue = false; look.wrappedValue = .zero
                }
            }
        }
    }

    /// While the pointer is over it: a blink every few seconds.
    private func startBlinking() {
        guard !mascotStill, blinker.wrappedValue == nil else { return }
        blinker.wrappedValue = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Double.random(in: 2.5...5)))
                guard !Task.isCancelled else { return }
                withAnimation(.spring(response: 0.08, dampingFraction: 1)) { blinking.wrappedValue = true }
                try? await Task.sleep(for: .milliseconds(110))
                withAnimation(.spring(response: 0.2, dampingFraction: 0.6)) { blinking.wrappedValue = false }
            }
        }
    }
}

/// The mascot in VibeNotch's own notices. Connected: it pops up glad (^ ^), then looks as usual.
/// Could not connect: crossed eyes (the whole line shakes once, see `ShakesOnce`).
struct IslandMascot: View {
    let eyes: Mascot.Eyes
    private let shown: State<Mascot.Eyes?>
    private let pop: State<CGFloat>

    init(eyes: Mascot.Eyes) {
        self.eyes = eyes
        let glad = eyes == .open && !mascotStill
        shown = State(initialValue: glad ? .happy : nil)
        pop = State(initialValue: glad ? 0.55 : 1)
    }

    var body: some View {
        Mascot(eyes: shown.wrappedValue ?? eyes, width: 22)
            .scaleEffect(pop.wrappedValue, anchor: .bottom)
            .onAppear {
                guard !mascotStill, eyes == .open else { return }
                withAnimation(.spring(response: 0.35, dampingFraction: 0.5)) { pop.wrappedValue = 1 }
                // From ^ ^ to shut, then the eyes pop open.
                mascotStep(0.85, nil) { shown.wrappedValue = .asleep }
                mascotStep(0.9, .spring(response: 0.28, dampingFraction: 0.5)) { shown.wrappedValue = nil }
            }
    }
}

/// VibeNotch could not do something (crossed eyes): its notice's line shakes once, like a wrong password field.
struct ShakesOnce: ViewModifier {
    let active: Bool
    private let phase = State<CGFloat>(initialValue: 0)
    func body(content: Content) -> some View {
        content
            .modifier(Shake(phase: phase.wrappedValue))
            .onAppear { if active, !mascotStill { mascotStep(0.25, .linear(duration: 0.5)) { phase.wrappedValue = 1 } } }
    }
}

/// A shake that dies away: three swings over `phase` 0…1.
private struct Shake: GeometryEffect {
    var phase: CGFloat
    var animatableData: CGFloat {
        get { phase }
        set { phase = newValue }
    }
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: sin(phase * .pi * 6) * 4 * (1 - phase), y: 0))
    }
}

/// Hello and goodbye under the notch: the black notch and its chin are the mascot's body, the chin has the eyes.
/// Hello: the eyes open with a pop, look left and right, blink, then fly up into the wing and become the chats'
/// status dots (with no chats they shut again). Goodbye: heavy lids, a last flicker, shut.
struct MascotFace: View {
    let eyes: Mascot.Eyes
    let ui: NotchUIState
    private let lid: State<CGFloat>
    private let look = State(initialValue: CGSize.zero)
    private let flight = State<CGFloat>(initialValue: 0)

    /// The eyes' centre below the notch, and the chin's height (the event's content height).
    static let eyeY: CGFloat = 9
    static let chin: CGFloat = 25
    /// How long each takes, as the notch shows them (with Reduce Motion: only the lids, as before).
    static func duration(hello: Bool, still: Bool) -> TimeInterval { still ? (hello ? 1.4 : 1.0) : (hello ? 2.6 : 1.7) }

    init(eyes: Mascot.Eyes, ui: NotchUIState) {
        self.eyes = eyes
        self.ui = ui
        lid = State(initialValue: eyes == .open ? 0 : 1)
    }

    var body: some View {
        GeometryReader { g in
            let mid = g.size.width / 2, y = ui.notchHeight + Self.eyeY
            EyesShape(left: CGPoint(x: mid - 13, y: y), right: CGPoint(x: mid + 13, y: y), radius: 5, line: 2.4,
                      reach: CGSize(width: 3.5, height: 2.5), lid: lid.wrappedValue, look: look.wrappedValue,
                      targets: targets, targetRadius: 3, flight: flight.wrappedValue)
                .fill(Color.white.opacity(0.9))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear(perform: run)
    }

    /// The first two dots of the first wing with dots (each 6 wide in a slot of 8, 4 apart), in the notch's top
    /// row. The eyes land under them: the dots are drawn over the event.
    private var targets: [CGPoint] {
        guard ui.providerCount > 0, let z = ui.dotZones.first else { return [] }
        let a = CGPoint(x: z.lowerBound + 4, y: ui.notchHeight / 2)
        let b = z.upperBound - z.lowerBound >= 20 ? CGPoint(x: z.lowerBound + 16, y: a.y) : a
        return [a, b]
    }

    private func run() {
        let still = ui.reduceMotion
        if eyes == .open {
            guard !still else { mascotStep(0.45, .easeInOut(duration: 0.2)) { lid.wrappedValue = 1 }; return }
            mascotStep(0.45, .spring(response: 0.3, dampingFraction: 0.48)) { lid.wrappedValue = 1 }
            mascotStep(0.9, .spring(response: 0.35, dampingFraction: 0.75)) { look.wrappedValue = CGSize(width: -1, height: 0) }
            mascotStep(1.2, .spring(response: 0.4, dampingFraction: 0.75)) { look.wrappedValue = CGSize(width: 1, height: 0) }
            mascotStep(1.5, .spring(response: 0.1, dampingFraction: 1)) { lid.wrappedValue = 0 }
            mascotStep(1.62, .spring(response: 0.22, dampingFraction: 0.6)) { lid.wrappedValue = 1 }
            mascotStep(1.75, .spring(response: 0.35, dampingFraction: 0.8)) { look.wrappedValue = .zero }
            mascotStep(1.95, .spring(response: 0.55, dampingFraction: 0.72)) {
                if targets.isEmpty { lid.wrappedValue = 0 } else { flight.wrappedValue = 1 }
            }
        } else {
            guard !still else { mascotStep(0.45, .easeInOut(duration: 0.2)) { lid.wrappedValue = 0 }; return }
            mascotStep(0.35, .spring(response: 0.55, dampingFraction: 1)) { lid.wrappedValue = 0.42 }
            mascotStep(0.75, .spring(response: 0.3, dampingFraction: 0.75)) { lid.wrappedValue = 0.72 }
            mascotStep(0.95, .spring(response: 0.7, dampingFraction: 1)) {
                lid.wrappedValue = 0; look.wrappedValue = CGSize(width: 0, height: 0.6)
            }
        }
    }
}

/// The mascot in the settings: a click and it hops — crouches, stretches up, lands squashed, blinks on the push.
/// `shy`: VibeNotch hides from screenshots and screen recording, and the mascot shuts its eyes too.
struct HoppingMascot: View {
    var shy = false
    private let y = State<CGFloat>(initialValue: 0)
    private let sx = State<CGFloat>(initialValue: 1)
    private let sy = State<CGFloat>(initialValue: 1)
    private let blink = State(initialValue: false)

    var body: some View {
        Mascot(eyes: blink.wrappedValue || shy ? .asleep : .open, width: 22, dressed: true)
            .animation(mascotStill ? nil : .spring(response: 0.3, dampingFraction: 0.55), value: shy)
            .scaleEffect(x: sx.wrappedValue, y: sy.wrappedValue, anchor: .bottom)
            .offset(y: y.wrappedValue)
            .contentShape(Rectangle())
            .onTapGesture(perform: hop)
    }

    private func hop() {
        guard !mascotStill else {
            withAnimation(.easeInOut(duration: 0.15)) { y.wrappedValue = -5 }
            mascotStep(0.15, .easeInOut(duration: 0.15)) { y.wrappedValue = 0 }
            return
        }
        mascotStep(0, .spring(response: 0.12, dampingFraction: 0.7)) { sy.wrappedValue = 0.8; sx.wrappedValue = 1.12; blink.wrappedValue = true }
        mascotStep(0.11, .spring(response: 0.26, dampingFraction: 0.7)) { y.wrappedValue = -8 }
        mascotStep(0.11, .spring(response: 0.16, dampingFraction: 0.55)) { sy.wrappedValue = 1.12; sx.wrappedValue = 0.92; blink.wrappedValue = false }
        mascotStep(0.29, .spring(response: 0.25, dampingFraction: 0.6)) { sy.wrappedValue = 1; sx.wrappedValue = 1 }
        mascotStep(0.33, .spring(response: 0.24, dampingFraction: 1)) { y.wrappedValue = 0 }
        mascotStep(0.47, .spring(response: 0.1, dampingFraction: 0.7)) { sy.wrappedValue = 0.86; sx.wrappedValue = 1.08 }
        mascotStep(0.56, .spring(response: 0.32, dampingFraction: 0.42)) { sy.wrappedValue = 1; sx.wrappedValue = 1 }
    }
}

/// The empty notch notices the pointer coming up under it: the eyes peek out of its chin and look at the
/// pointer; touching the notch opens the panel as always, moving away hides them again.
struct PeekingEyes: View {
    /// Where the pointer is, -1 (left) … 1 (right).
    let look: CGFloat
    let notchHeight: CGFloat
    private let open = State(initialValue: false)

    var body: some View {
        GeometryReader { g in
            let mid = g.size.width / 2, y = notchHeight + MascotFace.eyeY
            EyesShape(left: CGPoint(x: mid - 13, y: y), right: CGPoint(x: mid + 13, y: y), radius: 5, line: 2.4,
                      reach: CGSize(width: 3.5, height: 2.5), lid: open.wrappedValue ? 1 : 0, look: CGSize(width: look, height: 0.6))
                .fill(Color.white.opacity(0.9))
        }
        .animation(mascotStill ? nil : .spring(response: 0.25, dampingFraction: 0.8), value: look)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear {
            mascotStep(0.1, mascotStill ? .easeInOut(duration: 0.2) : .spring(response: 0.3, dampingFraction: 0.48)) { open.wrappedValue = true }
        }
    }
}
