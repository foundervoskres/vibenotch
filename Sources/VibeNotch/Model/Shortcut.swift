import AppKit

/// The keyboard shortcut that opens and closes the panel: a key by its code (the same key on any
/// layout — "`" is "ё" on a Russian one) and modifiers. Stored in VibeNotch's own defaults.
struct Shortcut: Equatable {
    var keyCode: UInt16
    var modifiers: NSEvent.ModifierFlags
    /// ⌃`
    static let standard = Shortcut(keyCode: 50, modifiers: .control)

    static let relevant: NSEvent.ModifierFlags = [.control, .option, .shift, .command]

    init(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) {
        self.keyCode = keyCode
        self.modifiers = modifiers.intersection(Self.relevant)
    }

    /// A key pressed while recording: it needs ⌃, ⌥ or ⌘ (a bare key or ⇧ alone would type), and a key
    /// VibeNotch can name.
    init?(keyCode: UInt16, pressed: NSEvent.ModifierFlags) {
        let m = pressed.intersection(Self.relevant)
        guard !m.intersection([.control, .option, .command]).isEmpty, Self.names[keyCode] != nil else { return nil }
        self.init(keyCode: keyCode, modifiers: m)
    }

    /// "⌃`", "⌥⌘K".
    var display: String {
        var s = ""
        if modifiers.contains(.control) { s += "⌃" }
        if modifiers.contains(.option) { s += "⌥" }
        if modifiers.contains(.shift) { s += "⇧" }
        if modifiers.contains(.command) { s += "⌘" }
        return s + (Self.names[keyCode] ?? "?")
    }

    // MARK: Storage ("50:262144")

    var stored: String { "\(keyCode):\(modifiers.rawValue)" }

    init?(stored: String) {
        let p = stored.split(separator: ":")
        guard p.count == 2, let k = UInt16(p[0]), let m = UInt(p[1]), Self.names[k] != nil else { return nil }
        let mods = NSEvent.ModifierFlags(rawValue: m).intersection(Self.relevant)
        guard !mods.intersection([.control, .option, .command]).isEmpty else { return nil }
        self.init(keyCode: k, modifiers: mods)
    }

    static func load(_ d: UserDefaults = .standard) -> Shortcut {
        d.string(forKey: Pref.panelShortcut).flatMap(Shortcut.init(stored:)) ?? .standard
    }

    func save(_ d: UserDefaults = .standard) {
        if self == .standard { d.removeObject(forKey: Pref.panelShortcut) } else { d.set(stored, forKey: Pref.panelShortcut) }
    }

    /// The keys a shortcut can use, named as on a US keyboard (key codes do not depend on the layout).
    static let names: [UInt16: String] = {
        var n: [UInt16: String] = [
            0: "A", 11: "B", 8: "C", 2: "D", 14: "E", 3: "F", 5: "G", 4: "H", 34: "I", 38: "J", 40: "K", 37: "L", 46: "M",
            45: "N", 31: "O", 35: "P", 12: "Q", 15: "R", 1: "S", 17: "T", 32: "U", 9: "V", 13: "W", 7: "X", 16: "Y", 6: "Z",
            29: "0", 18: "1", 19: "2", 20: "3", 21: "4", 23: "5", 22: "6", 26: "7", 28: "8", 25: "9",
            50: "`", 27: "-", 24: "=", 33: "[", 30: "]", 42: "\\", 41: ";", 39: "'", 43: ",", 47: ".", 44: "/",
            49: "Space", 36: "↩", 48: "⇥", 123: "←", 124: "→", 125: "↓", 126: "↑",
        ]
        for (i, code) in [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111].enumerated() { n[UInt16(code)] = "F\(i + 1)" }
        return n
    }()
}
