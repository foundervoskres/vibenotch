import AppKit
import Testing
import VibeNotchKit
@testable import VibeNotch

/// The panel's shortcut: what it is, how it is kept, and the keys of the panel it opens.
@MainActor
@Suite struct ShortcutTests {
    @Test func standardIsControlGrave() {
        #expect(Shortcut.standard.keyCode == 50)
        #expect(Shortcut.standard.display == "⌃`")
    }

    @Test func storedAndReadBack() {
        let s = Shortcut(keyCode: 40, modifiers: [.option, .command])
        #expect(Shortcut(stored: s.stored) == s)
        #expect(s.display == "⌥⌘K")
        for bad in ["", "x", "40", "40:abc", "999:262144", "40:0", "40:131072"] {   // unknown key, no ⌃⌥⌘ (⇧ alone)
            #expect(Shortcut(stored: bad) == nil, "\(bad)")
        }
    }

    @Test func savedOnlyWhenNotTheStandard() {
        let d = UserDefaults(suiteName: "vibenotch.tests.shortcut")!
        d.removePersistentDomain(forName: "vibenotch.tests.shortcut")
        #expect(Shortcut.load(d) == .standard)
        let s = Shortcut(keyCode: 49, modifiers: [.control, .option])
        s.save(d)
        #expect(Shortcut.load(d) == s)
        Shortcut.standard.save(d)
        #expect(d.string(forKey: Pref.panelShortcut) == nil)
        d.set("garbage", forKey: Pref.panelShortcut)
        #expect(Shortcut.load(d) == .standard)
    }

    @Test func recordedKeysNeedAModifier() {
        #expect(Shortcut(keyCode: 40, pressed: [.shift]) == nil)
        #expect(Shortcut(keyCode: 40, pressed: []) == nil)
        #expect(Shortcut(keyCode: 40, pressed: [.command, .capsLock]) == Shortcut(keyCode: 40, modifiers: .command))
    }

    /// The shortcut is the lock plus opening.
    @Test func shortcutWorksTheLock() {
        #expect(PanelShortcut.action(open: false, locked: false) == .openAndLock)   // closed: open it, locked
        #expect(PanelShortcut.action(open: true, locked: false) == .openAndLock)    // opened by the pointer: lock it
        #expect(PanelShortcut.action(open: true, locked: true) == .closeAndUnlock)  // locked: close and unlock
        #expect(PanelShortcut.action(open: false, locked: true) == .openAndLock)    // a lock left from before, panel out of the way
    }
}

/// ↑↓ and Return in the panel opened with the shortcut.
@MainActor
@Suite struct PanelKeysTests {
    @Test func stepsStopAtTheEnds() {
        let keys = ["a", "b", "c"]
        #expect(SessionStore.step(keys, from: nil, down: true) == "a")    // first ↓: the first chat
        #expect(SessionStore.step(keys, from: nil, down: false) == "c")   // first ↑: the last one
        #expect(SessionStore.step(keys, from: "a", down: true) == "b")
        #expect(SessionStore.step(keys, from: "c", down: true) == "c")    // no wrapping
        #expect(SessionStore.step(keys, from: "a", down: false) == "a")
        #expect(SessionStore.step(keys, from: "gone", down: true) == "a")
        #expect(SessionStore.step([], from: nil, down: true) == nil)
    }

    func store() -> SessionStore {
        let s = SessionStore()
        s.runningAgents = ["claude-code"]
        for (id, parent) in [("p", nil), ("c", "p"), ("q", nil)] as [(String, String?)] {
            var e = AgentEvent(agent: "claude-code", session: id, kind: .turnStart, ts: Date(), cwd: "/p")
            e.parent = parent
            s.apply(e)
        }
        return s
    }

    @Test func hiddenSubChatsAreSkipped() {
        let s = store()
        s.expandedParents.remove("claude-code:p")
        #expect(!s.selectableKeys.contains("claude-code:c"))
        s.expandedParents.insert("claude-code:p")
        #expect(s.selectableKeys.contains("claude-code:c"))
        s.expandedParents.remove("claude-code:p")
    }

    func key(_ code: UInt16) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                         characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!
    }

    @Test func returnOpensTheSelectedChat() {
        let s = store()
        let ui = NotchUIState()
        let model = AppModel(store: s, system: SystemMonitor(), ports: PortsModel(), processes: ProcessMonitor(), ui: ui)
        let kb = PanelKeyboard(model: model)
        var opened: [String] = [], closed: [Bool] = []
        kb.open = { opened.append($0.key) }
        kb.onClose = { closed.append($0) }
        #expect(kb.handle(key(125)) == nil)                     // ↓
        #expect(ui.selected == s.selectableKeys.first)
        #expect(kb.handle(key(36)) == nil)                      // Return: the chat opens, the panel closes and unlocks
        #expect(opened == [s.selectableKeys.first!])
        #expect(closed == [false])                              // the keyboard goes to the chat's app
        #expect(kb.handle(key(53)) == nil)                      // Esc: closes and unlocks, keyboard back
        #expect(closed == [false, true])
        #expect(kb.handle(key(0)) != nil)                       // other keys pass through
    }
}
