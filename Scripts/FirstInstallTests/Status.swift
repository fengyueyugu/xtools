import AppKit

extension FirstInstallTests {
    static func status() {
        let name = "test.xtools.first.status." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let preferences = MenuBarPreferences(defaults: defaults)
        precondition(MenuBarPreferences.defaultChevrons(systemMajor: 26))
        precondition(!MenuBarPreferences.defaultChevrons(systemMajor: 27))
        preferences.setChevrons(true)
        let reload = MenuBarPreferences(defaults: defaults)
        precondition(reload.showChevrons)
        let glyph = XToolsStatusItem.icon(chevrons: true)
        precondition(glyph.isTemplate && glyph.size.width <= 18 && glyph.size.height <= 18)
        let off = XToolsStatusItem.icon(chevrons: false)
        precondition(glyph.tiffRepresentation != off.tiffRepresentation && glyph.tiffRepresentation != nil)
        let display = MenuBarDisplay(id: "air", name: "Air", frame: CGRect(x: 0, y: 0, width: 1470, height: 956),
            visibleFrame: CGRect(x: 0, y: 60, width: 1470, height: 862),
            bounds: CGRect(x: 0, y: 0, width: 1470, height: 956), barHeight: 34,
            rightOfNotch: CGRect(x: 824, y: 922, width: 646, height: 34))
        func state(_ x: CGFloat, visible: Bool = true) -> StatusItemPresence {
            XToolsStatusItem.presence(visible: visible, frame: CGRect(x: x, y: 923, width: 22, height: 32), displays: [display])
        }
        precondition(state(910) == .registered && state(700) == .obscured && state(811) == .obscured)
        precondition(state(951, visible: false) == .hidden)
        precondition(XToolsStatusItem.presence(visible: true, frame: nil, displays: [display]) == .unconfirmed)
        print("PASS: compact glyph, macOS 26/27 defaults, independent user preference, M2 Air notch, hidden and unconfirmed slots")
    }
}
