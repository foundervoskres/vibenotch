import SwiftUI
import VibeNotchKit

enum Theme {
    static let clay = Color(red: 0xD9 / 255, green: 0x77 / 255, blue: 0x57 / 255)
    static let amber = Color(red: 0xEF / 255, green: 0x9F / 255, blue: 0x27 / 255)
    static let teal = Color(red: 0x5D / 255, green: 0xCA / 255, blue: 0xA5 / 255)
    static let red = Color(red: 0xE2 / 255, green: 0x4B / 255, blue: 0x4A / 255)
    /// Working and in the background: plain white, apart from every colour that asks for something
    /// (clay is Claude's own colour, on its mark only).
    static let working = Color.white.opacity(0.85)
    /// Red text on glass: lighter, since `red` is as dark as light glass and does not stand out from it.
    static let redOnGlass = Color(red: 0xFF / 255, green: 0x7A / 255, blue: 0x73 / 255)
    static let text = Color.white.opacity(0.94)
    static let secondary = Color.white.opacity(0.58)
    /// Hints, owners, quiet times: still readable on black (about 5:1).
    static let tertiary = Color.white.opacity(0.5)
    /// Control Center–style tile.
    static let tileFill = Color.white.opacity(0.07)
    static let hairline = Color.white.opacity(0.09)
    /// A row under the pointer or chosen with the keys.
    static let highlight = Color.white.opacity(0.08)
    /// A gauge (CPU, memory) with nothing to say: neutral.
    static let gauge = Color.white.opacity(0.75)

    static func color(_ s: SessionStatus) -> Color {
        switch s {
        case .working, .background: return working
        case .waiting: return amber
        case .idle: return teal
        case .error: return red
        }
    }

    /// The same states on a light surface (a light menu bar): darker, so each still stands out from white.
    static func colorOnLight(_ s: SessionStatus) -> Color {
        switch s {
        case .working, .background: return Color.black.opacity(0.75)
        case .waiting: return Color(red: 0xB8 / 255, green: 0x6E / 255, blue: 0x00 / 255)
        case .idle: return Color(red: 0x1E / 255, green: 0x8F / 255, blue: 0x6B / 255)
        case .error: return Color(red: 0xC4 / 255, green: 0x2B / 255, blue: 0x2A / 255)
        }
    }

    /// Load (0…1): neutral, red only when it is high enough to matter (amber and teal mean chat states).
    static func load(_ v: Double) -> Color { v >= 0.85 ? red : gauge }
}

/// Black notch silhouette: concave "ears" at the top, rounded bottom corners. All four values animate.
struct NotchShape: Shape {
    var topRadius: CGFloat
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { .init(topRadius, bottomRadius) }
        set { topRadius = newValue.first; bottomRadius = newValue.second }
    }

    func path(in r: CGRect) -> Path {
        let t = topRadius
        let b = max(0, min(bottomRadius, r.height - t, (r.width - 2 * t) / 2))
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.minX + t, y: r.minY + t), control: CGPoint(x: r.minX + t, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX + t, y: r.maxY - b))
        p.addQuadCurve(to: CGPoint(x: r.minX + t + b, y: r.maxY), control: CGPoint(x: r.minX + t, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - t - b, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX - t, y: r.maxY - b), control: CGPoint(x: r.maxX - t, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - t, y: r.minY + t))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: r.maxX - t, y: r.minY))
        p.closeSubpath()
        return p
    }
}

struct StatusDot: View {
    var color: Color
    var size: CGFloat = 6
    /// "In the background": a ring instead of a filled dot.
    var hollow = false
    /// Inside the ring: the surface the dot sits on.
    var ground = Color.black
    var body: some View {
        if hollow {
            Circle().fill(ground).overlay(Circle().strokeBorder(color, lineWidth: min(1.5, size * 0.25)))
                .frame(width: size, height: size)
        } else {
            Circle().fill(color).frame(width: size, height: size)
        }
    }
}

extension StatusDot {
    init(status: SessionStatus, size: CGFloat = 6) {
        self.init(color: Theme.color(status), size: size, hollow: status == .background)
    }
}

/// A progress ring that eases to new values.
struct Ring: View {
    var value: Double          // 0…1
    var color: Color
    var lineWidth: CGFloat = 3
    var track: Color = Color.white.opacity(0.12)
    /// Off for values that refresh every couple of seconds: easing them would keep rendering.
    var animated = true

    var body: some View {
        ZStack {
            Circle().stroke(track, lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(0.002, min(1, value)))
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .padding(lineWidth / 2)
        .animation(animated ? .easeInOut(duration: 0.6) : nil, value: value)
    }
}

/// Agent mark in a circle: Claude in clay, Codex neutral.
/// The agent's real app icon (read from the installed app at run time), or a symbol if the app is missing.
struct AgentBadge: View {
    var agent: String
    var size: CGFloat = 28

    var body: some View {
        if let icon = AppIcons.icon(for: agent) {
            Image(nsImage: icon).resizable().interpolation(.high).frame(width: size, height: size)
        } else {
            ZStack {
                Circle().fill(agent == AgentInfo.claude ? Theme.clay.opacity(0.2) : Color.white.opacity(0.1))
                AgentGlyph(agent: agent, size: size * 0.46)
            }
            .frame(width: size, height: size)
        }
    }
}

@MainActor
enum AppIcons {
    private static var cache: [String: NSImage?] = [:]
    private static var apps: [String: NSImage] = [:]

    /// An app's own icon, from its bundle (the Mac row's list).
    static func icon(app path: String) -> NSImage {
        if let hit = apps[path] { return hit }
        let img = NSWorkspace.shared.icon(forFile: path)
        img.size = NSSize(width: 32, height: 32)
        if apps.count > 32 { apps.removeAll() }
        apps[path] = img
        return img
    }

    static func icon(for agent: String) -> NSImage? {
        if let hit = cache[agent] { return hit }
        var found: NSImage?
        for id in AgentInfo.appBundleIds(agent) {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                let img = NSWorkspace.shared.icon(forFile: url.path)
                img.size = NSSize(width: 64, height: 64)
                found = img
                break
            }
        }
        cache[agent] = .some(found)
        return found
    }
}

struct AgentGlyph: View {
    var agent: String
    var size: CGFloat = 12
    var body: some View {
        Image(systemName: agent == AgentInfo.claude ? "asterisk" : agent == AgentInfo.codex ? "chevron.left.forwardslash.chevron.right" : "sparkles")
            .font(.system(size: size, weight: .bold))
            .foregroundStyle(agent == AgentInfo.claude ? Theme.clay : Color.white.opacity(0.75))
    }
}

/// Round header button (pin, settings).
struct CircleButton: View {
    var symbol: String
    var active = false
    var glass = false
    var help: String
    var action: () -> Void
    private let hover = State(initialValue: false)

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(active ? Color.black : Theme.text)
                .frame(width: 28, height: 28)
                .hudFill(Circle(), primary: active, glass: glass, hover: hover.wrappedValue)
                .contentShape(Circle())   // the whole circle clicks, not just the glyph (glass is not hit-tested)
        }
        .buttonStyle(.plain)
        .onHover { hover.wrappedValue = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

extension View {
    /// A control's background: solid white for the main action, gray otherwise — Liquid Glass with the glass
    /// look (a white tint barely shows on glass, so the main action stays solid). Never a color: color means status.
    @ViewBuilder func hudFill<S: Shape>(_ shape: S, primary: Bool, glass: Bool, hover: Bool = false) -> some View {
        if glass, !primary, #available(macOS 26.0, *) {
            self.glassEffect(.regular.interactive(), in: shape)
        } else {
            self.background(shape.fill(primary ? Color.white.opacity(0.92) : Color.white.opacity(hover ? 0.18 : 0.12)))
        }
    }
}
