import AppKit
import VibeNotchKit
import SwiftUI

/// Everything the views need, in one place.
@MainActor
final class AppModel {
    let store: SessionStore
    let system: SystemMonitor
    let ports: PortsModel
    let processes: ProcessMonitor
    let ui: NotchUIState
    let updates: Updates
    var openSettings: () -> Void = {}
    var togglePinned: () -> Void = {}
    var toggleMac: () -> Void = {}
    var openIsland: () -> Void = {}
    var closeIsland: () -> Void = {}

    init(store: SessionStore, system: SystemMonitor, ports: PortsModel, processes: ProcessMonitor, ui: NotchUIState,
         updates: Updates? = nil) {
        self.store = store; self.system = system; self.ports = ports; self.processes = processes; self.ui = ui
        self.updates = updates ?? Updates()
    }
}

// MARK: - Root: one persistent silhouette

struct NotchRootView: View {
    let model: AppModel

    var body: some View {
        let ui = model.ui
        ZStack(alignment: .top) {
            Silhouette(ui: ui)
            // The glass look: the glass of the open panel or an event grows out of the notch with the spring (it
            // comes in notch-sized) and shrinks back into it; then it goes (`glassOpen`), under the black notch.
            if ui.glass, ui.glassOpen, !ui.showsFace {
                let closed = GlassShape(size: CGSize(width: ui.collapsedWidth, height: ui.notchHeight), radius: 10, top: ui.earRadius)
                let now = ui.mode == .collapsed ? closed
                    : GlassShape(size: ui.shapeSize, radius: ui.isExpanded ? 32 : 20, top: ui.earRadius)
                Color.clear.transition(.modifier(active: closed, identity: now))
            }

            // Content layers are inserted/removed with opacity transitions. Animating the opacity of a
            // persistent subtree makes the renderer rasterise it offscreen every frame, and CoreGraphics
            // then caches glyphs for each frame's sub-pixel offset — memory grows with every open/close.
            // Their words fade in and out once, on the content inserted for this opening only (`contentIn`).
            if ui.mode == .island {
                IslandContent(model: model)
                    .frame(width: ui.islandWidth, height: ui.islandHeight, alignment: .top)
                    .opacity(ui.contentIn ? 1 : 0)
                    .transition(.opacity)
            }
            // The closed notch stays black on the glass look, over the glass that grows out of it. Not under the
            // mascot's face: there the black silhouette is the notch, and the eyes fly up over it into the dots.
            if ui.glass && !ui.showsFace {
                NotchShape(topRadius: ui.earRadius, bottomRadius: 10)
                    .fill(Color.black)
                    .frame(width: ui.collapsedWidth, height: ui.notchHeight)
            }

            // Invisible twin that is laid out but never drawn: the expanded height is known before opening.
            ExpandedContent(model: model, live: false)
                .frame(width: ui.expandedOuterWidth)
                .fixedSize(horizontal: false, vertical: true)
                .background(GeometryReader { g in Color.clear.preference(key: HeightKey.self, value: g.size.height) })
                .hidden()
                .allowsHitTesting(false)

            if ui.isExpanded {
                ExpandedContent(model: model, live: true)
                    .frame(width: ui.expandedOuterWidth)
                    .fixedSize(horizontal: false, vertical: true)
                    .opacity(ui.contentIn ? 1 : 0)
                    .transition(.opacity)
            }

            // An event while the panel is open: the panel's own notch grows into it, over the top of the
            // panel (the list does not move), like the closed notch does. Only the black shape animates its
            // size; the content comes and goes with opacity (no animated mask over text).
            if ui.isExpanded {
                let event = ui.panelEvent
                NotchShape(topRadius: ui.earRadius, bottomRadius: event ? 20 : 10)
                    .fill(Color.black)
                    // The classic panel is black too: a hairline and a shadow set the event apart.
                    .overlay(NotchShape(topRadius: ui.earRadius, bottomRadius: event ? 20 : 10)
                        .stroke(Color.white.opacity(event && !ui.glass ? 0.14 : 0), lineWidth: 1))
                    .shadow(color: .black.opacity(event ? 0.4 : 0), radius: 14, y: 6)
                    .frame(width: event ? ui.islandWidth : ui.collapsedWidth, height: event ? ui.islandHeight : ui.notchHeight)
                    .allowsHitTesting(false)
                    .transition(.identity)
            }
            if ui.isExpanded, ui.panelEvent {
                IslandContent(model: model)
                    .frame(width: ui.islandWidth, height: ui.islandHeight, alignment: .top)
                    .transition(.opacity)
            }

            // The collapsed notch is also the top row of the island, of the open panel and of an event in
            // it: same marks and dots at the same place in every mode, never removed or redrawn — the black
            // shape grows under them.
            CollapsedWings(model: model)
                .frame(width: ui.collapsedWidth, height: ui.notchHeight)
        }
        // No mask over the content: an animated mask makes the renderer re-rasterise the masked text
        // into a new image every frame, and CoreGraphics caches glyphs for every position (memory grows).
        // Instead content fades in and out with the same spring as the silhouette. Plain transitions only:
        // a transition with an animation of its own, cut short by the next open or close, could leave the
        // panel's content on screen with the panel closed (or keep it invisible with the panel open).
        .onPreferenceChange(HeightKey.self) { h in
            if h > 0, abs(h - ui.expandedHeight) > 0.5 {
                withAnimation(ui.isExpanded ? ui.spring : nil) { ui.expandedHeight = h }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background {
            // `--demo … --backdrop`: a neutral wallpaper behind the notch, so README screenshots
            // of this window's area contain nothing from the real screen.
            if CommandLine.arguments.contains("--backdrop") { DemoBackdrop() }
        }
        .environment(\.colorScheme, .dark)
    }
}

/// The classic look: one black notch that grows into the open panel or an event. On the glass look the glass
/// comes with the content (see above), and this stays the closed notch, growing only into the mascot's face:
/// always on screen, so its chin drops and goes back up with the spring instead of fading in and out.
private struct Silhouette: View {
    let ui: NotchUIState

    var body: some View {
        let black = !ui.glass || ui.showsFace
        let size = black ? ui.shapeSize : CGSize(width: ui.collapsedWidth, height: ui.notchHeight)
        let radius: CGFloat = !black || ui.mode == .collapsed ? 10 : ui.mode == .expanded ? 32 : 20
        NotchShape(topRadius: ui.earRadius, bottomRadius: radius)
            .fill(Color.black)
            .frame(width: size.width, height: size.height)
            .shadow(color: .black.opacity(black && ui.mode != .collapsed ? 0.45 : 0), radius: 18, y: 8)
    }
}

/// The glass of the open panel or an event at a size: notch-sized it is closed (see its transition above).
private struct GlassShape: ViewModifier {
    let size: CGSize
    let radius: CGFloat
    let top: CGFloat
    func body(content: Content) -> some View {
        content
            .frame(width: size.width, height: size.height)
            .background(GlassLayer(shape: NotchShape(topRadius: top, bottomRadius: radius)))
    }
}

/// Liquid Glass in a shape (macOS 26+); black before it.
struct GlassLayer<S: Shape>: View {
    let shape: S
    var body: some View {
        if #available(macOS 26.0, *) {
            Color.clear.glassEffect(.regular, in: shape)
        } else {
            shape.fill(Color.black)
        }
    }
}

/// The neutral demo wallpaper (`--backdrop`): blue-violet, so captures can be checked to contain nothing else.
struct DemoBackdrop: View {
    var body: some View {
        LinearGradient(colors: [Color(red: 0.42, green: 0.52, blue: 0.78), Color(red: 0.70, green: 0.62, blue: 0.82)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

struct IslandHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct HeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
