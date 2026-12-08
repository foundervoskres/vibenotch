import AppKit
import SwiftUI
import Testing
@testable import VibeNotch

/// An event under the closed notch: it goes by itself, waits under the pointer (and a little after),
/// and the notch above it still opens the panel. Points are given; the real pointer takes no part.
@MainActor
@Suite(.serialized) struct EventHoverTests {
    /// A controller laid out on this Mac's notch screen (nil on a Mac without a notch: nothing to test).
    func controller() -> (NotchController, NSRect)? {
        guard let screen = NotchController.notchScreen else { return nil }
        let c = NotchController()
        c.install { Color.clear }
        c.frozen = true          // the real pointer's moves are ignored; the test moves its own
        c.layout()
        c.ui.pinned = false
        return (c, screen.frame)
    }

    func wait(_ s: Double) async { try? await Task.sleep(for: .milliseconds(Int(s * 1000))) }

    @Test func goesByItself() async {
        guard let (c, _) = controller() else { return }
        c.present(Island(kind: .done, title: "Done", subtitle: "Chat", duration: 0.3))
        await wait(0.1)
        #expect(c.ui.mode == .island)
        await wait(0.5)
        #expect(c.ui.mode == .collapsed)
    }

    /// Pointed at, its time stands still; left, it goes on from there (not started over).
    @Test func waitsUnderThePointerThenGoesOn() async {
        guard let (c, f) = controller() else { return }
        c.present(Island(kind: .done, title: "Done", subtitle: "Chat", duration: 1))
        await wait(0.1)
        // On the event's text, below the notch.
        c.pointerMoved(to: NSPoint(x: f.midX, y: f.maxY - c.ui.notchHeight - 12))
        await wait(1.2)
        #expect(c.ui.mode == .island)            // 1.2 s pointed at took none of its second
        c.pointerMoved(to: NSPoint(x: f.midX, y: f.maxY - 400))
        await wait(1.2)
        #expect(c.ui.mode == .collapsed)         // the 0.9 s it had left, at full speed
    }

    @Test func theNotchStillOpensThePanel() async {
        guard let (c, f) = controller() else { return }
        c.present(Island(kind: .done, title: "Done", subtitle: "Chat", duration: 5))
        await wait(0.1)
        #expect(c.ui.mode == .island)
        c.pointerMoved(to: NSPoint(x: f.midX, y: f.maxY - c.ui.notchHeight / 2))   // the notch itself
        #expect(c.ui.mode == .expanded)
        await wait(0.6)
        #expect(c.ui.panelEvent)                  // the event goes on in the open panel's notch
        c.debugHold = false
        c.collapse()
    }

    /// The eyes peeking out of the empty notch: the pointer under it does not open the panel, the notch does.
    @Test func peekingEyesDoNotOpenThePanel() async {
        guard let (c, f) = controller() else { return }
        c.frozen = false                          // the eyes peek only when not frozen
        c.ui.peek = 0
        c.pointerMoved(to: NSPoint(x: f.midX, y: f.maxY - c.ui.notchHeight - 10))   // on the chin
        c.frozen = true
        #expect(c.ui.peek != nil)
        #expect(c.ui.mode == .collapsed)
        c.pointerMoved(to: NSPoint(x: f.midX, y: f.maxY - c.ui.notchHeight / 2))   // the notch itself
        #expect(c.ui.mode == .expanded)
        c.debugHold = false
        c.collapse()
    }

    /// A section closes and the panel ends above the pointer: it stays until the pointer leaves where it was.
    @Test func aPanelThatGotShorterUnderThePointerStays() async {
        guard let (c, f) = controller() else { return }
        func move(_ y: CGFloat) { c.pointerMoved(to: NSPoint(x: f.midX, y: f.maxY - y)) }
        c.ui.expandedHeight = 600
        move(c.ui.notchHeight / 2)
        #expect(c.ui.isExpanded)
        move(580)
        c.ui.expandedHeight = 400
        move(579)                                 // the pointer barely moves, as it does after a click
        await wait(0.15)
        #expect(c.ui.isExpanded)
        move(300)                                 // back on it: from here on its new edge counts
        move(500)
        await wait(0.15)
        #expect(!c.ui.isExpanded)

        c.ui.expandedHeight = 600
        move(c.ui.notchHeight / 2)
        move(580)
        c.ui.expandedHeight = 400
        move(650)                                 // past where it was: left
        await wait(0.15)
        #expect(!c.ui.isExpanded)
    }

    /// The rows below leave Earlier open; opening it closes them, for room.
    @Test func theRowsBelowLeaveEarlierOpen() {
        let ui = NotchUIState()
        ui.scheduleOpen = true
        ui.earlierOpen = true
        #expect(!ui.scheduleOpen)
        ui.scheduleOpen = true
        #expect(ui.earlierOpen)
        ui.macOpen = true
        #expect(ui.earlierOpen && !ui.scheduleOpen)
    }
}
