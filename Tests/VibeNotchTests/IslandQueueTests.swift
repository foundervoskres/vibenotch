import AppKit
import Foundation
import SwiftUI
import Testing
@testable import VibeNotch

/// Events come one at a time, in order, each once: whether they arrive together, while one is shown,
/// while the panel opens or closes, or after one is closed. None is lost or shown twice.
@MainActor
@Suite struct IslandQueueTests {
    func controller() -> NotchController {
        let c = NotchController()
        c.install { Color.clear }
        c.frozen = true                      // the real pointer takes no part
        c.ui.pinned = false
        return c
    }

    func island(_ title: String, _ duration: TimeInterval = 5, chat: String? = nil) -> Island {
        Island(kind: .done, title: title, duration: duration, sessionKey: chat)
    }

    func wait(_ s: Double) async { try? await Task.sleep(for: .milliseconds(Int(s * 1000))) }

    /// The events shown, in order, until none is on screen for a while (or `limit` seconds pass).
    func shown(_ c: NotchController, limit: Double = 6) async -> [String] {
        var seen: [String] = []
        var lastId: UUID?
        var idle = 0.0
        let start = Date()
        while Date().timeIntervalSince(start) < limit {
            let onScreen = c.ui.mode == .island || c.ui.panelEvent
            if onScreen, let i = c.ui.island, i.id != lastId { seen.append(i.title); lastId = i.id }
            idle = onScreen ? 0 : idle + 0.02
            if idle > 0.7 { break }
            await wait(0.02)
        }
        return seen
    }

    @Test func eventsArrivingTogetherComeInOrderOnce() async {
        let c = controller()
        for t in ["a", "b", "c"] { c.present(island(t, 0.2)) }
        #expect(await shown(c) == ["a", "b", "c"])
        #expect(c.ui.mode == .collapsed)
    }

    /// Each event's sound plays as it comes on screen, not when it joins the queue; a carried one not again.
    @Test func eachEventIsAnnouncedAsItShows() async {
        let c = controller()
        var announced: [String] = []
        c.onShowIsland = { announced.append($0.title) }
        for t in ["a", "b", "c"] { c.present(island(t, 0.3)) }
        await wait(0.1)
        #expect(announced == ["a"])
        #expect(await shown(c) == ["a", "b", "c"])
        #expect(announced == ["a", "b", "c"])
    }

    @Test func anEventArrivingWhileOneIsShownWaits() async {
        let c = controller()
        c.present(island("a", 0.4))
        await wait(0.1)
        c.present(island("b", 0.2))
        #expect(await shown(c) == ["a", "b"])
    }

    @Test func closingShowsTheNextOrGoesBack() async {
        let c = controller()
        c.present(island("a"))
        c.present(island("b"))
        await wait(0.1)
        #expect(c.ui.island?.title == "a")
        c.endIsland()                         // the close button
        #expect(c.ui.mode == .collapsed)
        await wait(0.7)
        #expect(c.ui.mode == .island && c.ui.island?.title == "b")
        c.endIsland()
        await wait(0.7)
        #expect(c.ui.mode == .collapsed)      // nothing left: back as it was
    }

    @Test func closingTheEventInTheOpenPanelKeepsThePanel() async {
        let c = controller()
        c.expand()
        c.present(island("a"))
        c.present(island("b"))
        await wait(0.5)
        #expect(c.ui.panelEvent && c.ui.island?.title == "a")
        c.endIsland()
        #expect(c.ui.isExpanded && !c.ui.panelEvent)
        await wait(0.7)
        #expect(c.ui.panelEvent && c.ui.island?.title == "b")
        c.endIsland()
        await wait(0.7)
        #expect(c.ui.isExpanded && !c.ui.panelEvent)
        c.collapse()
    }

    /// The panel opening and closing carries the event on screen with the time it has left.
    @Test func theEventGoesOnThroughThePanelOnceWithItsTime() async {
        let c = controller()
        c.present(island("a", 2))
        c.present(island("b", 0.3))
        await wait(0.5)
        let a = c.ui.island?.id
        c.expand()
        await wait(0.5)
        #expect(c.ui.panelEvent && c.ui.island?.id == a)
        let left = c.ui.islandClock?.left(at: Date()) ?? 0
        #expect(left > 0.8 && left < 1.6, "not started over: \(left) s left of 2")
        c.collapse()
        await wait(0.7)
        #expect(c.ui.mode == .island && c.ui.island?.id == a)
        #expect(await shown(c) == ["a", "b"])  // a goes on, then b; neither twice
    }

    @Test func openingAndClosingAtOnceLosesNothing() async {
        let c = controller()
        c.present(island("a", 1))
        await wait(0.1)
        c.expand()
        c.collapse()                          // before the event reached the open panel
        #expect(await shown(c) == ["a"])
        #expect(c.ui.mode == .collapsed)
    }

    @Test func anAnsweredChatTakesItsWaitingEventsAway() async {
        let c = controller()
        c.present(island("a", 0.3))
        c.present(island("b", 0.3, chat: "x"))
        c.present(island("c", 0.3))
        await wait(0.1)
        c.dismissIsland(sessionKey: "x")
        #expect(await shown(c) == ["a", "c"])
    }

    @Test func theQueueKeepsTheLatestFive() async {
        let c = controller()
        for n in 1...7 { c.present(island("\(n)", 0.1)) }
        #expect(await shown(c, limit: 8) == ["3", "4", "5", "6", "7"])
    }

    @Test func noEventsInTheMenuBar() async {
        let c = controller()
        c.ui.placement = .menubar
        c.present(island("one"))
        await wait(0.05)
        #expect(c.ui.island == nil)
        #expect(c.ui.mode == .collapsed)
    }
}
