/// Every key VibeNotch keeps in `UserDefaults`, in one place. Renaming one loses the user's value.
enum Pref {
    // Settings
    static let sounds = "sounds"
    static let hideWhenSharing = "hideWhenSharing"
    /// "auto" or "menubar" (`--display-mode=notch` forces the notch, for `make qa`). Also observed by key
    /// path (`UserDefaults.displayMode`).
    static let displayMode = "displayMode"
    static let look = "look"
    static let panelShortcut = "panelShortcut"
    /// Seconds a read chat stays in the list after its last activity.
    static let readLimit = "readLimit"
    // Remembered state
    static let notchPinned = "panelPinned"
    static let menuPinned = "menuPanelPinned"
    static let hiddenChats = "hiddenChats"
    static let keptChats = "keptChats"
    static let removedChats = "removedChats"
    static let expandedParents = "expandedParents"
    /// The "hooks connected" event was shown once.
    static let autoHooksDone = "autoHooksDone"
}
