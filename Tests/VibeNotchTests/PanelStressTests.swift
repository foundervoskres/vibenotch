import AppKit
import SwiftUI
import Testing
@testable import VibeNotch

/// Open, lock, close and events in a random (seeded) rush, as the pointer, the shortcut, Esc, the lock
/// button and events call them: after every step the panel is in one consistent state. (What is drawn
/// is checked by `--demo readme stress` with screenshots: that needs a screen.)
@MainActor
@Suite struct PanelStressTests {
    @Test func stateStaysConsistent() async {
        let c = NotchController()
        c.install { Color.clear }
        c.frozen = true                      // the real pointer takes no part
        c.ui.pinned = false                  // the lock is remembered in defaults other tests share
        var seed: UInt64 = 42
        func next(_ n: UInt64) -> UInt64 { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return (seed >> 33) % n }
        for n in 0..<400 {
            switch next(7) {
            case 0: c.expand()
            case 1: c.collapse()
            case 2:                          // ⌃`, as the app delegate does it
                switch PanelShortcut.action(open: c.ui.isExpanded, locked: c.ui.pinned) {
                case .closeAndUnlock: c.closeUnlocked()
                case .openAndLock: _ = c.openLocked()
                }
            case 3: if c.ui.pinned { c.closeUnlocked() }          // Esc
            case 4: c.togglePinned()                              // the lock button
            case 5: c.present(Island(kind: .done, title: "Done", subtitle: "Chat \(n)"))
            default: c.islandClicked()
            }
            if next(3) == 0 { try? await Task.sleep(for: .milliseconds(Int(next(60)))) }   // let delayed work run
            #expect(!c.ui.panelEvent || c.ui.isExpanded, "step \(n): an event in a closed panel")
            #expect(c.ui.mode != .island || c.ui.island != nil, "step \(n): an empty event")
            #expect(!c.ui.pinned || c.ui.isExpanded, "step \(n): locked but not open")
        }
        if c.ui.pinned { c.closeUnlocked() }
        c.collapse()
        c.ui.pinned = false
    }
}
