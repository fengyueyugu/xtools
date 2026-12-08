import Foundation

/// Editable query only. Never writes the user's stored hotkey preferences.
struct ShortcutQuery {
    private(set) var chord: ShortcutChord?
    private(set) var recording = false
    var filter = ""
    var lookup: ShortcutChord? { recording ? nil : chord }

    init(seed: ShortcutChord?) {
        chord = seed ?? ShortcutChord(keyCode:0,modifiers:.control)
    }

    mutating func recordingChanged(_ active: Bool) {
        recording = active
        if active {
            chord = nil
            filter = ""
        }
    }

    mutating func select(_ value: ShortcutChord?) {
        chord = value
        filter = ""
    }
}
