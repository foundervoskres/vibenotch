import AppKit
import SwiftUI
import Testing
@testable import VibeNotch

/// The lock rule: locked, the panel stays open; unlocked, it is open only while the pointer is on it —
/// even when no pointer move is reported.
@MainActor
@Suite struct PanelLockTests {
    private func controller() -> NotchController {
        let c = NotchController()
        c.install { Color.clear }
        c.pointer = { NSPoint(x: -10_000, y: -10_000) }   // far from the notch, and never reported as a move
        c.ui.pinned = false   // the lock is remembered in defaults other tests share
        return c
    }

    @Test func unlockedPanelClosesWithoutAMove() async {
        let c = controller()
        c.expand()
        // A few checks a second: closed well within 2 s, even with other tests busy on the main thread.
        for _ in 0..<20 where c.ui.isExpanded { try? await Task.sleep(for: .milliseconds(100)) }
        #expect(!c.ui.isExpanded, "open unlocked with the pointer away, it stayed open")
    }

    @Test func lockedPanelStays() async {
        let c = controller()
        _ = c.openLocked()
        try? await Task.sleep(for: .milliseconds(700))
        #expect(c.ui.isExpanded && c.ui.pinned)
        c.closeUnlocked()
        #expect(!c.ui.isExpanded && !c.ui.pinned)
    }

    @Test func unlockingWithThePointerAwayCloses() async {
        let c = controller()
        _ = c.openLocked()
        c.togglePinned()
        try? await Task.sleep(for: .milliseconds(300))
        #expect(!c.ui.pinned && !c.ui.isExpanded, "unlocked with the pointer away, it stayed open")
    }
}
